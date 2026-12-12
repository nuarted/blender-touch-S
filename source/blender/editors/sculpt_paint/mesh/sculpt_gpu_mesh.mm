/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: sculpting on the GPU, dense meshes, Metal side (see `sculpt_gpu_mesh.hh`). Compiled
 * with ARC.
 *
 * Its own device, queue and pipelines (the multires module in `sculpt_gpu.mm` keeps its own), the
 * kernels compiled once from the source below with Metal's safe (IEEE) math, so they compute what
 * the CPU computes. The mesh's arrays are wrapped where they are, for the dab: the pages around
 * an array form a Metal buffer and the array starts at an offset in it.
 *
 * A dab's work is laid out by BVH node: one threadgroup a node, its threads stepping through the
 * node's vertices. The nodes' vertex lists are copied once per BVH tree into one buffer.
 */

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

#include <mach/mach.h>
#include <mach/vm_page_size.h>

#include <atomic>
#include <mutex>
#include <optional>

#include "BLI_bit_vector.hh"
#include "BLI_bounds.hh"
#include "BLI_bounds_types.hh"
#include "BLI_math_geom_c.hh"
#include "BLI_math_matrix.hh"
#include "BLI_math_matrix_types.hh"
#include "BLI_math_quaternion.hh"
#include "BLI_function_ref.hh"
#include "BLI_index_mask.hh"
#include "BLI_string.hh"
#include "BLI_math_vector.hh"
#include "BLI_set.hh"
#include "BLI_task.hh"
#include "BLI_time.hh"

#include "DNA_brush_types.h"
#include "DNA_mesh_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_view3d_types.h"

#include "BKE_attribute.hh"
#include "BKE_brush.hh"
#include "BKE_colortools.hh"
#include "BKE_kelvinlet.h"
#include "BKE_mesh.hh"
#include "BKE_sharit_damage.hh"
#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_sculpt_timing.hh"
#include "BKE_subdiv.hh"
#include "BKE_subdiv_ccg.hh"
#include "BKE_subdiv_eval.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/sculpt_automask.hh"
#include "editors/sculpt_paint/mesh/sculpt_filter.hh"
#include "editors/sculpt_paint/mesh/sculpt_filter_mesh_sharit.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"
#include "editors/sculpt_paint/mesh/sculpt_smooth.hh"

#include "sculpt_gpu_mesh.hh"
#include "sculpt_gpu_texture.hh"
#include "sculpt_gpu_texture_msl.hh"
#include "sculpt_gpu_pose.hh"
#include "sculpt_gpu_warm.hh"
#include "sculpt_pose.hh"

#include "BLI_sharit_dev_switch.hh"

namespace blender::bke::pbvh {
/** Defined in `pbvh.cc` (#update_normals_mesh). */
using MeshGpuNormalsFn = bool (*)(const Object &object_orig,
                                  Span<float3> positions,
                                  OffsetIndices<int> faces,
                                  Span<int> corner_verts,
                                  GroupedSpan<int> vert_to_face_map,
                                  Span<MeshNode> nodes,
                                  const IndexMask &nodes_to_update,
                                  MutableSpan<float3> face_normals,
                                  MutableSpan<float3> vert_normals);
extern MeshGpuNormalsFn mesh_gpu_normals;
}  // namespace blender::bke::pbvh

namespace blender::ed::sculpt_paint::gpu_sculpt {

namespace {

/** Matches `Params` in the kernel source: plain 4-byte members only. */
struct Params {
  float location[3];
  float radius;
  float offset[3];
  float hardness;
  float view_normal[3];
  int front_face;
  int curve_preset;
  int use_mask;
  int use_hide_vert;
  int lut_size;
  float strength;
  int mode;
  int use_hide_poly;
  int pad;
  float plane[4];
  /* Clay Strips and the Plane brush: the brush's space (#calc_local_positions), its columns. */
  float mat[12];
  float roundness;
  float plane_trim;
  int use_plane_trim;
  float height;
  float depth;
  /* Grab: silhouette. */
  float test_dir[3];
  int silhouette;
  /* Crease: the sculpt normal the pinch is projected along. Layer: the brush's height. */
  float sculpt_normal[3];
  float layer_height;
  /* Snake Hook: the pinch, the projection's -1 / squared length of the grab delta (0: none), the
   * rake rotation (its axis and the angle's half at factor 1). */
  float pinch;
  float project_inv;
  int use_pinch;
  int use_rake;
  float rake_axis[3];
  float rake_half_angle;
  /* Scrape Multiplane: the second plane, the side filter, the plane trim's squared limit. */
  float plane2[4];
  int use_side_filter;
  float trim_limit_sq;
  /* Smooth: vertices on a mesh boundary are left to the CPU (their moves come out 0 here). */
  int skip_boundary;
  /* Mesh Filter Smooth: relative to the original positions. */
  int use_original;
  /* The stroke's auto-masking factors (by vertex, in buffer 17) multiply the factor. */
  int use_automask;
  /* Mesh Filter Random: the filter's seed. */
  int random_seed;
  /* The brush texture (#sculpt_texture_value, its pixels in buffer 18). */
  TextureParams tex;
  /* Layer with a persistent base (base positions and normals by vertex in buffers 19, 20). */
  int layer_persistent;
  int layer_invert;
  /* Surface Smooth: shape preservation and current-vertex weights. */
  float ss_alpha;
  float ss_beta;
  /* Elastic Snake Hook: the factor's scale (strength * 20) and #KelvinletParams (with
   * #BKE_kelvinlet_grab_triscale's weights and its divisor, computed as it does). */
  int elastic;
  float elastic_scale;
  float kv_a;
  float kv_b;
  float kv_c;
  float kv_rs[3];
  float kv_w[3];
  float kv_denom;
  /* Elastic Deform (#mesh_elastic_deform_brush): #KelvinletParams::f, for the scale and twist. */
  float kv_f;
  /* Pose (#mesh_pose_brush): the IK chain's segments (matrices in buffer 21, weights 22-29). */
  int pose_segments;
  /* Tube (projected) falloff: the distance measured in the plane through the location across
   * `tube_normal` (the stroke's view normal). */
  int tube;
  float tube_normal[3];
  /* Mesh Filter Sharpen (#calc_sharpen_filter): the filter cache's smooth ratio and intensify
   * detail strength. */
  float sharpen_ratio;
  float sharpen_intensify;
  /* Mesh Filter Surface Smooth (#calc_surface_smooth_filter): its averages fall back to the vertex's
   * own value without neighbors (#neighbor_data_average_mesh_check_loose); the brush's to 0. */
  int ss_check_loose;
  /* Draw Face Sets (#mesh_face_set_brush): the stroke's face set. */
  int face_set_id;
  /* Mesh Filter Relax / Relax Face Sets (#calc_relax_filter, #calc_relax_face_sets_filter): the face
   * sets filter on (Relax Face Sets), which way (#filter_verts_with_unique_face_sets_mesh's `unique`),
   * and whether the mesh has face sets (none: every vertex counts as having a unique one). */
  int relax_filter_face_sets;
  int relax_face_sets;
  int use_face_sets;
  /* Draw Vector Displacement (#mesh_vdm_brush, mode 7 of the offset pass): the texture's color is the
   * move, not a factor; #calc_vertex_displacement's strength, per-axis 1 / size squared, the inverse
   * brush matrix's 3x3 part (rows of `mat[i][j]`, j-th column = row j here) and the mirror flip. */
  int vdm;
  float vdm_strength;
  float vdm_size_inv[3];
  float vdm_mat[9];
  int vdm_flip;
};

/** One node's vertices for a dab, matches the kernels' `uint4`: where its vertices start in the
 * list, how many are its own (#MeshNode::verts), how many in all (#MeshNode::all_verts). */
struct Task {
  uint32_t start;
  uint32_t unique;
  uint32_t total;
  uint32_t pad;
};

/** Matches `AreaParams` in the kernel source. */
struct AreaParamsCPU {
  float location[3];
  float position_radius_sq;
  float view_normal[3];
  float normal_radius_sq;
  float position_radius_inv;
  float normal_radius_inv;
  int use_center;
  int use_normal;
  int use_hide_vert;
  int pad[3];
};

/** Matches `FusedParams` in the kernel source. */
struct FusedParamsCPU {
  float object_to_world[9];
  float world_to_object[9];
  float axis_1[3];
  float angle_1;
  float axis_2[3];
  float angle_2;
  float location[3];
  float radius;
  float scale[3];
  float displace;
  float grab_delta[3];
  float strength;
  float tip_scale_x;
  int flip;
  int kind;
  uint32_t task_count;
};

constexpr int CURVE_LUT_SIZE = 1024;
/** Threads of a node's threadgroup (at most; a pipeline may allow fewer). */
constexpr int GROUP_THREADS = 256;
/** Dabs reaching fewer vertices than this stay on the CPU: a GPU round trip costs a few tenths of
 * a millisecond, about what the CPU needs for this many (a huge brush on a 5.24M-face mesh reaches
 * about 150k). Smooth and the slide cost far more per vertex on the CPU. */
constexpr int64_t GPU_MIN_VERTS = 50000;
/**
 * Per brush, from the medians of 3 warm dense:10 runs on each side (`dense_runs/medians.md`; its
 * huge brush reaches ~200k vertices per dab, the medium one ~110k; each GPU call costs ~0.25 ms of
 * Metal latency besides its work): Smooth and Relax Slide win from small dabs on; Clay, Grab,
 * Twist, Thumb, Clay Strips, the plane brushes, Scrape Multiplane and Snake Hook win at the huge
 * size but not the medium one (Clay's and Clay Strips' reach is larger, so their dabs are bigger);
 * the light offset brushes (Draw, Draw Sharp, Layer, Crease, Blob, Inflate, Pinch, Clay Thumb) are
 * quicker on the CPU at 200k; the CPU's area sample is cheap at that size.
 */
constexpr int64_t GPU_MIN_VERTS_HEAVY = 10000;
constexpr int64_t GPU_MIN_VERTS_CLAY = 250000;
constexpr int64_t GPU_MIN_VERTS_GRAB = 150000;
constexpr int64_t GPU_MIN_VERTS_CLAY_STRIPS = 200000;
constexpr int64_t GPU_MIN_VERTS_EVEN = 100000;
constexpr int64_t GPU_MIN_VERTS_LIGHT = 200000;
constexpr int64_t GPU_MIN_VERTS_AREA = 400000;
/** A plane brush's dab whose area sample, plane and brush go in one submission
 * (#mesh_plane_fused_dab): one round trip for what took two. Measured against the CPU on a warm
 * 5.24M-face mesh, alternating in one session (`dense.md`, round 9); the vertices counted are those
 * of the nodes the brush is expected to reach.
 * - The Plane brush: even with the CPU up to ~120k, ahead from ~150k (Flatten 0.96 -> 0.66 ms a
 *   dab, Fill 0.85 -> 0.63; Scrape, cheap on the CPU, 0.60 -> 0.63).
 * - Clay Strips: ahead from ~100k (0.70 -> 0.64), 1.3 -> 0.96 at the largest.
 * - Clay: against Clay on the CPU with its auto-smooth on the GPU, even at ~47k, ahead from ~76k
 *   (0.86 -> 0.79), 1.22 -> 1.08 at ~150k. */
constexpr int64_t GPU_MIN_VERTS_FUSED_PLANE = 130000;
constexpr int64_t GPU_MIN_VERTS_FUSED_STRIPS = 80000;
constexpr int64_t GPU_MIN_VERTS_FUSED_CLAY = 60000;
/** A queued dab (#mesh_queue_drain) has no wait for its GPU work, so the light brushes win sooner.
 * Warm dense:10, ms/dab CPU vs queued (two runs each, queue depth 16), Draw / Inflate: ~76k
 * vertices 0.34 vs 0.28 / 0.38 vs 0.29; ~47k 0.30 vs 0.30 / 0.29 vs 0.24; ~24k 0.30 vs 0.26 /
 * 0.23 vs 0.24 (even within the noise); ~4k 0.12 vs 0.15 / 0.14 vs 0.18 (the CPU wins). */
constexpr int64_t GPU_MIN_VERTS_QUEUED = 50000;
/** Single-step mesh filters (#mesh_filter: Inflate, Scale, Sphere, Random) on meshes with fewer
 * vertices than this stay on the CPU (F6, brushes): at 98k and 393k vertices the GPU round trip
 * (~0.3 ms, two thirds of it waiting) cost more than the CPU's work. Smooth, whose iterations run
 * back to back (#mesh_filter_batch), keeps #GPU_MIN_VERTS. Provisional: to be measured. */
constexpr int64_t GPU_MIN_VERTS_FILTER = 400000;
/** Mesh Filter Sharpen and Surface Smooth (each vertex walks its neighbors twice; 11-20 CPU,
 * Sharpen: 393k 6.2 ms, 1.57M 18.9). A first guess, to set from a device run. */
constexpr int64_t GPU_MIN_VERTS_FILTER_NEIGHBORS = 300000;

/**
 * The development switches, read once per stroke at its first step (#begin_call): looking one up
 * lists the app's Documents folder (hundreds of files on test devices), a hitch of several
 * milliseconds inside a stroke every few seconds otherwise.
 */
struct Switches {
  /** `gpu_sculpt_off_`: everything on the CPU. */
  bool off = false;
  /** `gpu_dense_any_`: dabs of any size on the GPU (the checker's small mesh). */
  bool any = false;
  /** `gpu_dense_log_`: a line per GPU call in `sculpt_verify.log`. */
  bool log = false;
  /** `sculpt_verify_`: self-checks. */
  bool verify = false;
  /** Smooth dabs touching mesh boundaries split between the GPU and the CPU (`gpu_dense_noboundary_`
   * "on": those dabs run on the CPU). Checked against the CPU from an unshared start
   * (`gpu_dense_unshare_`): the CPU's first dab of a stroke reads stale shared positions in its
   * later iterations; the GPU's iterations are sequential. */
  bool boundary = true;
  /** `gpu_dense_nonormals_`, `gpu_dense_noarea_`: the normals or the area sample on the CPU. */
  bool no_normals = false;
  bool no_area = false;
  /** `gpu_dense_unshare_` (tests): each dab takes the mesh's positions for writing before
   * anything else, CPU run or GPU, so neither starts from positions shared with the
   * evaluated mesh (on the CPU those make the first dab's later Smooth iterations read the
   * positions from before the dab). */
  bool unshare = false;
  /** `gpu_dense_fixed_seed_` (tests): Mesh Filter Random's seed fixed, so runs can be compared. */
  bool fixed_seed = false;
  /** `gpu_dense_notex_`: dabs of brushes with a texture run on the CPU. */
  bool no_texture = false;
  /** `gpu_dense_noelastic_`: Elastic Deform on the CPU (#mesh_elastic_deform_brush). */
  bool no_elastic = false;
  /** `gpu_dense_nopose_`: the Pose brush on the CPU (#mesh_pose_brush). */
  bool no_pose = false;
  /** `gpu_dense_nosharpen_`: Mesh Filter Sharpen on the CPU (#mesh_filter). */
  bool no_sharpen = false;
  /** `gpu_dense_noenhance_`: Mesh Filter Enhance Details on the CPU (#mesh_filter); the Enhance
   * Details brush too (#mesh_enhance_details_brush). */
  bool no_enhance = false;
  /** `gpu_dense_novdm_`: Draw Vector Displacement on the CPU (#mesh_vdm_brush). */
  bool no_vdm = false;
  /** `gpu_dense_nofilterrelax_`: Mesh Filter Relax and Relax Face Sets on the CPU (#mesh_filter). */
  bool no_filter_relax = false;
  /** `gpu_dense_nofacesets_`: Draw Face Sets on the CPU (#mesh_face_set_brush). */
  bool no_face_sets = false;
  /** `gpu_dense_nofiltersurf_`: Mesh Filter Surface Smooth on the CPU (#mesh_filter). */
  bool no_filter_surface = false;
  /** `gpu_dense_nosmoothmask_`: Smooth Mask on the CPU (#mesh_smooth_mask_brush). */
  bool no_smooth_mask = false;
  /** Topology relax on the GPU (`gpu_dense_norelax_` "on": on the CPU). At full strength it
   * amplifies differences in the normals it reads, so it needs the GPU normals exact (they are, with
   * `precise::` square roots and divisions and no fused multiply-adds). */
  bool relax = true;
  /** `gpu_dense_queue_off_`: no queued dabs (each dab waits for its GPU work). */
  bool queue_off = false;
  /** `gpu_dense_queue_any_` (measurements): queued dabs of any size on the GPU; every other
   * call keeps its minimum. */
  bool queue_any = false;
  /** `gpu_dense_fused_off_`: no fused plane dabs (the area sample and the brush are two calls). */
  bool fused_off = false;
  /** `gpu_dense_fused_tight_` (tests): the expected nodes of a fused dab are searched narrower
   * than the brush, so every dab has nodes outside them (the path that completes those). */
  bool fused_tight = false;
  /** `gpu_dense_notube_`: tube (projected) falloff dabs on the CPU. */
  bool no_tube = false;
} g_switches;

void read_switches()
{
  /* `gpu_dense_cpu_`: dense meshes only (for CPU baselines without touching the checker's
   * `gpu_sculpt_off_` files). */
  g_switches.off = SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_dense_cpu_") ||
                   /* Only for the flip test's check that switch suffixes compare as numbers. */
                   SHARIT_DEV_SWITCH("gpu_dense_order_");
  g_switches.any = SHARIT_DEV_SWITCH("gpu_dense_any_");
  g_switches.log = SHARIT_DEV_SWITCH("gpu_dense_log_");
  g_switches.verify = SHARIT_DEV_SWITCH("sculpt_verify_");
  g_switches.boundary = !SHARIT_DEV_SWITCH("gpu_dense_noboundary_");
  g_switches.no_normals = SHARIT_DEV_SWITCH("gpu_dense_nonormals_");
  g_switches.no_area = SHARIT_DEV_SWITCH("gpu_dense_noarea_");
  g_switches.unshare = SHARIT_DEV_SWITCH("gpu_dense_unshare_");
  g_switches.fixed_seed = SHARIT_DEV_SWITCH("gpu_dense_fixed_seed_");
  g_switches.no_texture = SHARIT_DEV_SWITCH("gpu_dense_notex_");
  g_switches.no_elastic = SHARIT_DEV_SWITCH("gpu_dense_noelastic_");
  g_switches.no_pose = SHARIT_DEV_SWITCH("gpu_dense_nopose_");
  g_switches.no_sharpen = SHARIT_DEV_SWITCH("gpu_dense_nosharpen_");
  g_switches.no_smooth_mask = SHARIT_DEV_SWITCH("gpu_dense_nosmoothmask_");
  g_switches.no_filter_surface = SHARIT_DEV_SWITCH("gpu_dense_nofiltersurf_");
  g_switches.no_enhance = SHARIT_DEV_SWITCH("gpu_dense_noenhance_");
  g_switches.no_face_sets = SHARIT_DEV_SWITCH("gpu_dense_nofacesets_");
  g_switches.no_filter_relax = SHARIT_DEV_SWITCH("gpu_dense_nofilterrelax_");
  g_switches.no_vdm = SHARIT_DEV_SWITCH("gpu_dense_novdm_");
  g_switches.relax = !SHARIT_DEV_SWITCH("gpu_dense_norelax_");
  g_switches.queue_off = SHARIT_DEV_SWITCH("gpu_dense_queue_off_");
  g_switches.queue_any = SHARIT_DEV_SWITCH("gpu_dense_queue_any_");
  g_switches.fused_off = SHARIT_DEV_SWITCH("gpu_dense_fused_off_");
  g_switches.fused_tight = SHARIT_DEV_SWITCH("gpu_dense_fused_tight_");
  g_switches.no_tube = SHARIT_DEV_SWITCH("gpu_dense_notube_");
}

/** The smallest fused dab worth the GPU, by brush. */
int64_t fused_min_verts(const MeshFusedKind kind)
{
  switch (kind) {
    case MeshFusedKind::Plane:
      return GPU_MIN_VERTS_FUSED_PLANE;
    case MeshFusedKind::ClayStrips:
      return GPU_MIN_VERTS_FUSED_STRIPS;
    case MeshFusedKind::Clay:
      return GPU_MIN_VERTS_FUSED_CLAY;
  }
  return GPU_MIN_VERTS_FUSED_PLANE;
}

/** Whether a dab of this many vertices is worth the GPU (the switch `gpu_dense_any_`: any). */
bool dab_big_enough(const int64_t verts, const int64_t min_verts)
{
  return verts >= min_verts || g_switches.any;
}

/** The own vertices of the mask's nodes (cheap: no other work before it). */
int64_t mask_verts_num(const Span<bke::pbvh::MeshNode> nodes, const IndexMask &node_mask)
{
  int64_t verts = 0;
  node_mask.foreach_index([&](const int i) { verts += nodes[i].verts().size(); });
  return verts;
}

/** The Pose kernel (defined with #mesh_pose_brush), appended after #POSE_GPU_MSL. */
extern const char *pose_kernel_source;

const char *kernel_source = R"MSL(
#include <metal_stdlib>
using namespace metal;
/* No fused multiply-adds: the CPU code is built with `-ffp-contract=off`. */
#pragma METAL fp contract(off)

struct Params {
  float location[3];
  float radius;
  float offset[3];
  float hardness;
  float view_normal[3];
  int front_face;
  int curve_preset;
  int use_mask;
  int use_hide_vert;
  int lut_size;
  float strength;
  int mode;
  int use_hide_poly;
  int pad;
  float plane[4];
  /* Clay Strips and the Plane brush: the brush's space (#calc_local_positions), its columns. */
  float mat[12];
  float roundness;
  float plane_trim;
  int use_plane_trim;
  float height;
  float depth;
  /* Grab: silhouette. */
  float test_dir[3];
  int silhouette;
  /* Crease: the sculpt normal the pinch is projected along. Layer: the brush's height. */
  float sculpt_normal[3];
  float layer_height;
  /* Snake Hook: the pinch, the projection's -1 / squared length of the grab delta (0: none), the
   * rake rotation (its axis and the angle's half at factor 1). */
  float pinch;
  float project_inv;
  int use_pinch;
  int use_rake;
  float rake_axis[3];
  float rake_half_angle;
  /* Scrape Multiplane: the second plane, the side filter, the plane trim's squared limit. */
  float plane2[4];
  int use_side_filter;
  float trim_limit_sq;
  /* Smooth: vertices on a mesh boundary are left to the CPU (their moves come out 0 here). */
  int skip_boundary;
  /* Mesh Filter Smooth: relative to the original positions. */
  int use_original;
  /* The stroke's auto-masking factors (by vertex, in buffer 17) multiply the factor. */
  int use_automask;
  /* Mesh Filter Random: the filter's seed. */
  int random_seed;
  /* The brush texture (#sculpt_texture_value, its pixels in buffer 18). */
  SculptTexParams tex;
  /* Layer with a persistent base (base positions and normals by vertex in buffers 19, 20). */
  int layer_persistent;
  int layer_invert;
  /* Surface Smooth: shape preservation and current-vertex weights. */
  float ss_alpha;
  float ss_beta;
  /* Elastic Snake Hook: the factor's scale (strength * 20) and #KelvinletParams (with
   * #BKE_kelvinlet_grab_triscale's weights and its divisor, computed as it does). */
  int elastic;
  float elastic_scale;
  float kv_a;
  float kv_b;
  float kv_c;
  float kv_rs[3];
  float kv_w[3];
  float kv_denom;
  /* Elastic Deform (#mesh_elastic_deform_brush): #KelvinletParams::f, for the scale and twist. */
  float kv_f;
  /* Pose (#mesh_pose_brush): the IK chain's segments (matrices in buffer 21, weights 22-29). */
  int pose_segments;
  /* Tube (projected) falloff: the distance measured in the plane through the location across
   * `tube_normal` (the stroke's view normal). */
  int tube;
  float tube_normal[3];
  /* Mesh Filter Sharpen (#calc_sharpen_filter): the filter cache's smooth ratio and intensify
   * detail strength. */
  float sharpen_ratio;
  float sharpen_intensify;
  /* Mesh Filter Surface Smooth (#calc_surface_smooth_filter): its averages fall back to the vertex's
   * own value without neighbors (#neighbor_data_average_mesh_check_loose); the brush's to 0. */
  int ss_check_loose;
  /* Draw Face Sets (#mesh_face_set_brush): the stroke's face set. */
  int face_set_id;
  /* Mesh Filter Relax / Relax Face Sets (#calc_relax_filter, #calc_relax_face_sets_filter): the face
   * sets filter on (Relax Face Sets), which way (#filter_verts_with_unique_face_sets_mesh's `unique`),
   * and whether the mesh has face sets (none: every vertex counts as having a unique one). */
  int relax_filter_face_sets;
  int relax_face_sets;
  int use_face_sets;
  /* Draw Vector Displacement (#mesh_vdm_brush, mode 7 of the offset pass): the texture's color is the
   * move, not a factor; #calc_vertex_displacement's strength, per-axis 1 / size squared, the inverse
   * brush matrix's 3x3 part (rows of `mat[i][j]`, j-th column = row j here) and the mirror flip. */
  int vdm;
  float vdm_strength;
  float vdm_size_inv[3];
  float vdm_mat[9];
  int vdm_flip;
};

/* As #BKE_brush_calc_curve_factors, for a vertex inside the radius. */
static float curve_factor(const int preset, const float distance, const float radius,
                          constant float *lut, const int lut_size)
{
  const float radius_rcp = 1.0f / radius;
  const float factor = 1.0f - distance * radius_rcp;
  switch (preset) {
    case 0: { /* Custom: the curve sampled on the CPU. */
      const float t = clamp(distance * radius_rcp, 0.0f, 1.0f) * float(lut_size - 1);
      const int i = min(int(t), lut_size - 2);
      return mix(lut[i], lut[i + 1], t - float(i));
    }
    case 1: return 3.0f * factor * factor - 2.0f * factor * factor * factor;
    case 2: return sqrt(2.0f * factor - factor * factor);
    case 3: return sqrt(factor);
    case 4: return factor * factor;
    case 5: return factor;
    case 6: return factor * factor * factor * factor;
    case 7: return factor * (2.0f - factor);
    case 8: return 1.0f;
    case 9: return factor * factor * factor * (factor * (factor * 6.0f - 15.0f) + 10.0f);
  }
  return 0.0f;
}

static float3 load3(device const float *array, const uint i)
{
  return float3(array[i * 3], array[i * 3 + 1], array[i * 3 + 2]);
}

/* #calc_brush_distances: from the location, or with the tube falloff from the location to the
 * position's projection on the plane through the location across the view normal
 * (#closest_to_plane_normalized_v3). */
static float brush_distance(constant Params &p, const float3 location, const float3 position)
{
  if (p.tube != 0) {
    const float3 n = float3(p.tube_normal[0], p.tube_normal[1], p.tube_normal[2]);
    const float w = -(n.x * location.x + n.y * location.y + n.z * location.z);
    const float side = n.x * position.x + n.y * position.y + n.z * position.z + w;
    const float3 projected = float3(position.x + n.x * -side,
                                    position.y + n.y * -side,
                                    position.z + n.z * -side);
    const float3 d = projected - location;
    return sqrt(dot(d, d));
  }
  const float3 delta = location - position;
  return sqrt(dot(delta, delta));
}

/* What #calc_factors_common_mesh_indexed computes for a vertex (without clipping, which stays on
 * the CPU). */
static float brush_factor(constant Params &p, const float3 position, const uint vert,
                          device const float *normals, device const float *masks,
                          device const uchar *hide_vert, constant float *lut,
                          device const float *automask, device const uchar *tex_pixels)
{
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.use_hide_vert && hide_vert[vert] != 0) {
    factor = 0.0f;
  }
  if (p.front_face != 0) {
    const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
    factor *= max(dot(view_normal, load3(normals, vert)), 0.0f);
  }
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  float distance = brush_distance(p, location, position);
  const float radius = p.radius;
  if (distance >= radius) {
    return 0.0f;
  }
  if (p.hardness != 0.0f) {
    const float threshold = p.hardness * radius;
    if (p.hardness == 1.0f) {
      distance = distance < threshold ? 0.0f : radius;
    }
    else {
      const float radius_inv = 1.0f / radius;
      const float hardness_inv_rcp = 1.0f / (1.0f - p.hardness);
      distance = distance < threshold ? 0.0f :
                                        (distance * radius_inv - p.hardness) * hardness_inv_rcp * radius;
    }
  }
  if (distance >= radius || factor == 0.0f) {
    return 0.0f;
  }
  factor *= curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
  /* #auto_mask::calc_vert_factors comes after the curve. */
  if (p.use_automask != 0) {
    factor *= automask[vert];
  }
  /* #calc_brush_texture_factors (skips factors of 0). Not for the vector displacement brush (its
   * texture gives the move). */
  if (p.tex.enabled != 0 && p.vdm == 0 && factor != 0.0f) {
    factor *= sculpt_texture_value(p.tex, tex_pixels, position);
  }
  return factor;
}

/* Draw (mode 0): each vertex moves by the offset times its factor. Inflate (1): along its normal,
 * scaled by the offset per axis. Clay (2): toward the plane, by strength. */
kernel void mesh_offset(device float *positions [[buffer(0)]],
                        device const float *normals [[buffer(1)]],
                        device const float *masks [[buffer(2)]],
                        device const uint4 *tasks [[buffer(3)]],
                        constant Params &p [[buffer(4)]],
                        constant float *lut [[buffer(5)]],
                        device const int *node_verts [[buffer(7)]],
                        device const uchar *hide_vert [[buffer(8)]],
                        device const float *automask [[buffer(17)]],
                        device const uchar *tex_pixels [[buffer(18)]],
                        device const float *detail_directions [[buffer(19)]],
                        uint group [[threadgroup_position_in_grid]],
                        uint local [[thread_position_in_threadgroup]],
                        uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  const float3 offset = float3(p.offset[0], p.offset[1], p.offset[2]);
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const float3 position = load3(positions, vert);
    const float factor = brush_factor(p, position, vert, normals, masks, hide_vert, lut, automask, tex_pixels);
    if (factor == 0.0f) {
      continue;
    }
    float3 translation;
    if (p.mode == 1) {
      translation = load3(normals, vert) * offset * factor;
    }
    else if (p.mode == 2) {
      /* #calc_closest_to_plane: #closest_to_plane_normalized_v3, minus the position. */
      const float3 plane_normal = float3(p.plane[0], p.plane[1], p.plane[2]);
      const float side = position.x * p.plane[0] + position.y * p.plane[1] +
                         position.z * p.plane[2] + p.plane[3];
      translation = plane_normal * -side;
      translation = translation * p.strength;
      translation = translation * factor;
    }
    else if (p.mode == 4) {
      /* Pinch (`pinch.cc`): toward the brush's center along the stroke's x and z axes (in the
       * first two columns of `mat`), by the factor times the strength. */
      const float3 location = float3(p.location[0], p.location[1], p.location[2]);
      const float3 stroke_x = float3(p.mat[0], p.mat[1], p.mat[2]);
      const float3 stroke_z = float3(p.mat[3], p.mat[4], p.mat[5]);
      const float3 disp = location - position;
      const float3 x_disp = stroke_x *
                            (disp.x * stroke_x.x + disp.y * stroke_x.y + disp.z * stroke_x.z);
      const float3 z_disp = stroke_z *
                            (disp.x * stroke_z.x + disp.y * stroke_z.y + disp.z * stroke_z.z);
      translation = x_disp + z_disp;
      translation = translation * (factor * p.strength);
    }
    else if (p.mode == 5) {
      /* Clay Thumb (`clay_thumb.cc`): to the closest point on the plane
       * (#closest_to_plane_normalized_v3), by the factor times the strength. */
      const float side = position.x * p.plane[0] + position.y * p.plane[1] +
                         position.z * p.plane[2] + p.plane[3];
      const float3 closest = float3(position.x + p.plane[0] * -side,
                                    position.y + p.plane[1] * -side,
                                    position.z + p.plane[2] * -side);
      translation = closest - position;
      translation = translation * (factor * p.strength);
    }
    else if (p.mode == 7) {
      /* Draw Vector Displacement (`draw_vector_displacement.cc`, #calc_faces): the texture's color
       * by the factor, then #calc_vertex_displacement. */
      float3 t = sculpt_texture_rgb_area(p.tex, tex_pixels, position) * factor;
      t = t * p.vdm_strength;
      if (p.vdm_strength < 0.0f) {
        t.x *= -1.0f;
        t.y *= -1.0f;
      }
      t.x *= p.vdm_size_inv[0];
      t.y *= p.vdm_size_inv[1];
      t.z *= p.vdm_size_inv[2];
      /* #mul_mat3_m4_v3. */
      const float x = t.x;
      const float y = t.y;
      t = float3(x * p.vdm_mat[0] + y * p.vdm_mat[3] + p.vdm_mat[6] * t.z,
                 x * p.vdm_mat[1] + y * p.vdm_mat[4] + p.vdm_mat[7] * t.z,
                 x * p.vdm_mat[2] + y * p.vdm_mat[5] + p.vdm_mat[8] * t.z);
      /* #symmetry_flip. */
      if ((p.vdm_flip & 1) != 0) {
        t.x = -t.x;
      }
      if ((p.vdm_flip & 2) != 0) {
        t.y = -t.y;
      }
      if ((p.vdm_flip & 4) != 0) {
        t.z = -t.z;
      }
      translation = t;
    }
    else if (p.mode == 6) {
      /* Enhance Details (`enhance_details.cc`, #calc_faces): the stroke's detail direction by the
       * factor times the strength. */
      translation = load3(detail_directions, vert) * (factor * p.strength);
    }
    else {
      translation = offset * factor;
    }
    positions[vert * 3] = position.x + translation.x;
    positions[vert * 3 + 1] = position.y + translation.y;
    positions[vert * 3 + 2] = position.z + translation.z;
  }
}

/* #bke::mesh::face_find_adjacent_verts. */
static int2 adjacent_verts(const int face, const int vert, device const int *face_offsets,
                           device const int *corner_verts)
{
  const int start = face_offsets[face];
  const int end = face_offsets[face + 1];
  int corner = start;
  for (int c = start; c < end; c++) {
    if (corner_verts[c] == vert) {
      corner = c;
      break;
    }
  }
  const int prev = corner == start ? end - 1 : corner - 1;
  const int next = corner == end - 1 ? start : corner + 1;
  return int2(corner_verts[prev], corner_verts[next]);
}

constant int MAX_LISTED_NEIGHBORS = 32;

/* Whether `neighbor` came up before face slot `face_i` (#append_neighbors_to_vector's order). */
static bool neighbor_seen(const int neighbor, const int vert, const int first, const int face_i,
                          device const int *face_offsets, device const int *corner_verts,
                          device const int *vert_faces, device const uchar *hide_poly,
                          const int use_hide_poly)
{
  for (int j = first; j < face_i; j++) {
    const int face = vert_faces[j];
    if (use_hide_poly && hide_poly[face] != 0) {
      continue;
    }
    const int2 n = adjacent_verts(face, vert, face_offsets, corner_verts);
    if (n.x == neighbor || n.y == neighbor) {
      return true;
    }
  }
  return false;
}

/* The average (#bke::attribute_math::mix_indices) of `values` (3 floats per vertex) over the
 * vertex's neighbors as #calc_vert_neighbors / #vert_neighbors_get_mesh list them (for a vertex
 * not on a boundary, also #calc_vert_neighbors_interior), `fallback` when it has none; their
 * number in `r_count`. */
static float3 neighbor_average_counted(const uint vert, const float3 fallback,
                                       device const float *positions, device const int *face_offsets,
                                       device const int *corner_verts,
                                       device const int *vert_face_offsets,
                                       device const int *vert_faces, device const uchar *hide_poly,
                                       const int use_hide_poly, thread int &r_count)
{
  const int first = vert_face_offsets[vert];
  const int last = vert_face_offsets[vert + 1];
  int listed[MAX_LISTED_NEIGHBORS];
  int count = 0;
  bool overflow = false;
  for (int i = first; i < last && !overflow; i++) {
    const int face = vert_faces[i];
    if (use_hide_poly && hide_poly[face] != 0) {
      continue;
    }
    const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
    for (int s = 0; s < 2; s++) {
      const int neighbor = s == 0 ? n.x : n.y;
      bool found = false;
      for (int k = count - 1; k >= 0; k--) {
        if (listed[k] == neighbor) {
          found = true;
          break;
        }
      }
      if (found) {
        continue;
      }
      if (count == MAX_LISTED_NEIGHBORS) {
        overflow = true;
        break;
      }
      listed[count++] = neighbor;
    }
  }
  if (!overflow) {
    r_count = count;
    if (count == 0) {
      return fallback;
    }
    const float weight = precise::divide(1.0f, float(count));
    float3 accum = float3(0.0f);
    for (int k = 0; k < count; k++) {
      accum += load3(positions, uint(listed[k])) * weight;
    }
    return accum;
  }
  /* Many neighbors: walk the faces again for each (no list). */
  count = 0;
  for (int i = first; i < last; i++) {
    const int face = vert_faces[i];
    if (use_hide_poly && hide_poly[face] != 0) {
      continue;
    }
    const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
    if (!neighbor_seen(n.x, int(vert), first, i, face_offsets, corner_verts, vert_faces, hide_poly,
                       use_hide_poly))
    {
      count++;
    }
    if (n.y != n.x && !neighbor_seen(n.y, int(vert), first, i, face_offsets, corner_verts,
                                     vert_faces, hide_poly, use_hide_poly))
    {
      count++;
    }
  }
  r_count = count;
  const float weight = precise::divide(1.0f, float(count));
  float3 accum = float3(0.0f);
  for (int i = first; i < last; i++) {
    const int face = vert_faces[i];
    if (use_hide_poly && hide_poly[face] != 0) {
      continue;
    }
    const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
    if (!neighbor_seen(n.x, int(vert), first, i, face_offsets, corner_verts, vert_faces, hide_poly,
                       use_hide_poly))
    {
      accum += load3(positions, uint(n.x)) * weight;
    }
    if (n.y != n.x && !neighbor_seen(n.y, int(vert), first, i, face_offsets, corner_verts,
                                     vert_faces, hide_poly, use_hide_poly))
    {
      accum += load3(positions, uint(n.y)) * weight;
    }
  }
  return accum;
}

/* #neighbor_data_average_mesh_check_loose (Smooth): the position itself without neighbors. */
static float3 neighbor_average(const uint vert, const float3 position,
                               device const float *positions, device const int *face_offsets,
                               device const int *corner_verts, device const int *vert_face_offsets,
                               device const int *vert_faces, device const uchar *hide_poly,
                               const int use_hide_poly)
{
  int count;
  return neighbor_average_counted(vert, position, positions, face_offsets, corner_verts,
                                  vert_face_offsets, vert_faces, hide_poly, use_hide_poly, count);
}

/* Smooth, one iteration: each vertex's move toward the average of its neighbors, by its factor
 * times the strength (#do_smooth_brush_mesh), into `moves` (by vertex). */
kernel void mesh_smooth(device const float *positions [[buffer(0)]],
                        device const float *normals [[buffer(1)]],
                        device const float *masks [[buffer(2)]],
                        device const uint4 *tasks [[buffer(3)]],
                        constant Params &p [[buffer(4)]],
                        constant float *lut [[buffer(5)]],
                        device float *moves [[buffer(6)]],
                        device const int *node_verts [[buffer(7)]],
                        device const uchar *hide_vert [[buffer(8)]],
                        device const int *face_offsets [[buffer(9)]],
                        device const int *corner_verts [[buffer(10)]],
                        device const int *vert_face_offsets [[buffer(11)]],
                        device const int *vert_faces [[buffer(12)]],
                        device const uchar *hide_poly [[buffer(13)]],
                        device const ulong *boundary_bits [[buffer(16)]],
                        device const float *automask [[buffer(17)]],
                        device const uchar *tex_pixels [[buffer(18)]],
                        uint group [[threadgroup_position_in_grid]],
                        uint local [[thread_position_in_threadgroup]],
                        uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const float3 position = load3(positions, vert);
    const float factor = brush_factor(p, position, vert, normals, masks, hide_vert, lut, automask, tex_pixels) *
                         p.strength;
    float3 translation = float3(0.0f);
    const bool boundary = p.skip_boundary != 0 &&
                          ((boundary_bits[vert >> 6] >> ulong(vert & 63u)) & 1ul) != 0;
    if (factor != 0.0f && !boundary) {
      const float3 average = neighbor_average(vert, position, positions, face_offsets,
                                              corner_verts, vert_face_offsets, vert_faces,
                                              hide_poly, p.use_hide_poly);
      translation = (average - position) * factor;
    }
    moves[vert * 3] = translation.x;
    moves[vert * 3 + 1] = translation.y;
    moves[vert * 3 + 2] = translation.z;
  }
}

/* The moves of #mesh_smooth, applied. */
kernel void mesh_apply_moves(device float *positions [[buffer(0)]],
                             device const uint4 *tasks [[buffer(3)]],
                             device const float *moves [[buffer(6)]],
                             device const int *node_verts [[buffer(7)]],
                             uint group [[threadgroup_position_in_grid]],
                             uint local [[thread_position_in_threadgroup]],
                             uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const float3 move = load3(moves, vert);
    if (move.x == 0.0f && move.y == 0.0f && move.z == 0.0f) {
      continue;
    }
    positions[vert * 3] += move.x;
    positions[vert * 3 + 1] += move.y;
    positions[vert * 3 + 2] += move.z;
  }
}

/* A node's bounds (#update_node_bounds_mesh: all its vertices), 6 floats a node. */
kernel void mesh_node_bounds(device const float *positions [[buffer(0)]],
                             device const uint4 *tasks [[buffer(3)]],
                             device float *bounds [[buffer(6)]],
                             device const int *node_verts [[buffer(7)]],
                             uint group [[threadgroup_position_in_grid]],
                             uint local [[thread_position_in_threadgroup]],
                             uint threads [[threads_per_threadgroup]],
                             uint simd_lane [[thread_index_in_simdgroup]],
                             uint simd_group [[simdgroup_index_in_threadgroup]],
                             uint simd_groups [[simdgroups_per_threadgroup]])
{
  threadgroup float3 group_min[32];
  threadgroup float3 group_max[32];
  const uint4 task = tasks[group];
  float3 lo = float3(INFINITY), hi = float3(-INFINITY);
  for (uint i = local; i < task.z; i += threads) {
    const float3 position = load3(positions, uint(node_verts[task.x + i]));
    lo = min(lo, position);
    hi = max(hi, position);
  }
  lo = simd_min(lo);
  hi = simd_max(hi);
  if (simd_lane == 0) {
    group_min[simd_group] = lo;
    group_max[simd_group] = hi;
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (local == 0) {
    for (uint g = 1; g < simd_groups; g++) {
      lo = min(lo, group_min[g]);
      hi = max(hi, group_max[g]);
    }
    device float *out = bounds + group * 6;
    out[0] = lo.x; out[1] = lo.y; out[2] = lo.z;
    out[3] = hi.x; out[4] = hi.y; out[5] = hi.z;
  }
}

/* #normalize_v3 (C): times the reciprocal of the length. */
static float3 normalize_v3_c(const float3 n)
{
  float d = n.x * n.x + n.y * n.y + n.z * n.z;
  if (d > 1.0e-35f) {
    d = precise::sqrt(d);
    return n * precise::divide(1.0f, d);
  }
  return float3(0.0f);
}

/* #math::normalize: divided by the length. */
static float3 normalize_cpp(const float3 n, thread float &r_length)
{
  float d = n.x * n.x + n.y * n.y + n.z * n.z;
  if (d > 1.0e-35f) {
    d = precise::sqrt(d);
    r_length = d;
    return float3(precise::divide(n.x, d), precise::divide(n.y, d), precise::divide(n.z, d));
  }
  r_length = 0.0f;
  return float3(0.0f);
}

static float3 cross_v3(const float3 a, const float3 b)
{
  return float3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
}

/* The face normals of the nodes' faces (#bke::mesh::face_normal_calc). Tasks: where a node's
 * faces start in the list, and how many. */
kernel void mesh_face_normals(device const float *positions [[buffer(0)]],
                              device const uint4 *tasks [[buffer(3)]],
                              device float *face_normals [[buffer(6)]],
                              device const int *node_faces [[buffer(7)]],
                              device const int *face_offsets [[buffer(9)]],
                              device const int *corner_verts [[buffer(10)]],
                              uint group [[threadgroup_position_in_grid]],
                              uint local [[thread_position_in_threadgroup]],
                              uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const int face = node_faces[task.x + i];
    const int start = face_offsets[face];
    const int size = face_offsets[face + 1] - start;
    float3 normal;
    if (size == 4) {
      /* #normal_quad_v3. */
      const float3 v1 = load3(positions, uint(corner_verts[start]));
      const float3 v2 = load3(positions, uint(corner_verts[start + 1]));
      const float3 v3 = load3(positions, uint(corner_verts[start + 2]));
      const float3 v4 = load3(positions, uint(corner_verts[start + 3]));
      normal = normalize_v3_c(cross_v3(v1 - v3, v2 - v4));
    }
    else if (size == 3) {
      /* #math::normal_tri. */
      const float3 v1 = load3(positions, uint(corner_verts[start]));
      const float3 v2 = load3(positions, uint(corner_verts[start + 1]));
      const float3 v3 = load3(positions, uint(corner_verts[start + 2]));
      float length;
      normal = normalize_cpp(cross_v3(v1 - v2, v2 - v3), length);
    }
    else {
      /* #normal_calc_ngon: Newell's method. */
      normal = float3(0.0f);
      float3 prev = load3(positions, uint(corner_verts[start + size - 1]));
      for (int c = 0; c < size; c++) {
        const float3 curr = load3(positions, uint(corner_verts[start + c]));
        normal.x += (prev.y - curr.y) * (prev.z + curr.z);
        normal.y += (prev.z - curr.z) * (prev.x + curr.x);
        normal.z += (prev.x - curr.x) * (prev.y + curr.y);
        prev = curr;
      }
      normal = normalize_v3_c(normal);
    }
    if (normal.x == 0.0f && normal.y == 0.0f && normal.z == 0.0f) {
      normal.z = 1.0f;
    }
    face_normals[face * 3] = normal.x;
    face_normals[face * 3 + 1] = normal.y;
    face_normals[face * 3 + 2] = normal.z;
  }
}

/* The vertex normals of the nodes' vertices, own and shared (#normals_calc_verts_simple). Tasks
 * as the brushes' (all the node's vertices). */
kernel void mesh_vert_normals(device const float *face_normals [[buffer(1)]],
                              device const uint4 *tasks [[buffer(3)]],
                              device float *vert_normals [[buffer(6)]],
                              device const int *node_verts [[buffer(7)]],
                              device const int *vert_face_offsets [[buffer(11)]],
                              device const int *vert_faces [[buffer(12)]],
                              uint group [[threadgroup_position_in_grid]],
                              uint local [[thread_position_in_threadgroup]],
                              uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.z; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    float3 sum = float3(0.0f);
    for (int f = vert_face_offsets[vert]; f < vert_face_offsets[vert + 1]; f++) {
      sum += load3(face_normals, uint(vert_faces[f]));
    }
    float length;
    float3 normal = normalize_cpp(sum, length);
    if (length == 0.0f) {
      normal = float3(0.0f, 0.0f, 1.0f);
    }
    vert_normals[vert * 3] = normal.x;
    vert_normals[vert * 3 + 1] = normal.y;
    vert_normals[vert * 3 + 2] = normal.z;
  }
}

/* The mask, hide and front face part of a vertex's factor. */
static float base_factor(constant Params &p, const uint vert, const float3 normal,
                         device const float *masks, device const uchar *hide_vert)
{
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.use_hide_vert && hide_vert[vert] != 0) {
    factor = 0.0f;
  }
  if (p.front_face != 0) {
    const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
    factor *= max(dot(view_normal, normal), 0.0f);
  }
  return factor;
}

/* #apply_hardness_to_distances and the curve at radius 1, for a distance under 1 (else 0). */
static float unit_falloff(constant Params &p, float distance, constant float *lut)
{
  if (p.hardness != 0.0f) {
    if (p.hardness == 1.0f) {
      distance = distance < p.hardness ? 0.0f : 1.0f;
    }
    else {
      distance = distance < p.hardness ? 0.0f : (distance - p.hardness) * (1.0f / (1.0f - p.hardness));
    }
  }
  if (distance >= 1.0f) {
    return 0.0f;
  }
  return curve_factor(p.curve_preset, distance, 1.0f, lut, p.lut_size);
}

/* #math::transform_point with the brush's space: the 3x3 part times the point, then the
 * location. */
static float3 to_local(constant Params &p, const float3 position)
{
  float3 local = float3(p.mat[0], p.mat[1], p.mat[2]) * position.x;
  local += float3(p.mat[3], p.mat[4], p.mat[5]) * position.y;
  local += float3(p.mat[6], p.mat[7], p.mat[8]) * position.z;
  local += float3(p.mat[9], p.mat[10], p.mat[11]);
  return local;
}

/* Clay Strips (`clay_strips.cc`, #calc_faces): the factor from the vertex's place in the strip's
 * space, where the strip is the square -1..1 and the plane is z = 0. */
kernel void mesh_clay_strips(device float *positions [[buffer(0)]],
                             device const float *normals [[buffer(1)]],
                             device const float *masks [[buffer(2)]],
                             device const uint4 *tasks [[buffer(3)]],
                             constant Params &p [[buffer(4)]],
                             constant float *lut [[buffer(5)]],
                             device const int *node_verts [[buffer(7)]],
                             device const uchar *hide_vert [[buffer(8)]],
                             device const float *automask [[buffer(17)]],
                             device const uchar *tex_pixels [[buffer(18)]],
                             uint group [[threadgroup_position_in_grid]],
                             uint local [[thread_position_in_threadgroup]],
                             uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const float3 position = load3(positions, vert);
    float factor = base_factor(p, vert, p.front_face ? load3(normals, vert) : float3(0.0f),
                               masks, hide_vert);
    const float3 strip = to_local(p, position);
    /* #apply_z_axis_factors, #apply_plane_trim_factors. */
    factor *= max(0.0f, strip.z * (1.0f - strip.z));
    if (p.use_plane_trim != 0 && strip.z > p.plane_trim) {
      factor = 0.0f;
    }
    /* #calc_brush_cube_distances in two dimensions. */
    const float2 a = abs(strip.xy);
    float distance;
    if (max(a.x, a.y) > 1.0f) {
      distance = 1.0f;
    }
    else {
      const float2 excess = max(a - float2(1.0f - p.roundness), float2(0.0f));
      if (max(excess.x, excess.y) == 0.0f) {
        distance = 0.0f;
      }
      else {
        const float roundness_rcp = p.roundness == 0.0f ? 0.0f : 1.0f / p.roundness;
        distance = min(length(excess) * roundness_rcp, 1.0f);
      }
    }
    /* #filter_distances_with_radius at radius 1. */
    if (distance >= 1.0f || factor == 0.0f) {
      continue;
    }
    factor *= unit_falloff(p, distance, lut);
    if (p.use_automask != 0) {
      factor *= automask[vert];
    }
    if (p.tex.enabled != 0 && factor != 0.0f) {
      factor *= sculpt_texture_value(p.tex, tex_pixels, position);
    }
    if (factor == 0.0f) {
      continue;
    }
    positions[vert * 3] = position.x + p.offset[0] * factor;
    positions[vert * 3 + 1] = position.y + p.offset[1] * factor;
    positions[vert * 3 + 2] = position.z + p.offset[2] * factor;
  }
}

/* The Plane brush (`plane.cc`, #calc_faces): the factor from the vertex's place in the plane's
 * space (radius 1 across, the height above and the depth below), the move along the plane's
 * normal by its height. */
kernel void mesh_plane(device float *positions [[buffer(0)]],
                       device const float *normals [[buffer(1)]],
                       device const float *masks [[buffer(2)]],
                       device const uint4 *tasks [[buffer(3)]],
                       constant Params &p [[buffer(4)]],
                       constant float *lut [[buffer(5)]],
                       device const int *node_verts [[buffer(7)]],
                       device const uchar *hide_vert [[buffer(8)]],
                       device const float *automask [[buffer(17)]],
                       device const uchar *tex_pixels [[buffer(18)]],
                       uint group [[threadgroup_position_in_grid]],
                       uint local [[thread_position_in_threadgroup]],
                       uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const float3 position = load3(positions, vert);
    float factor = base_factor(p, vert, p.front_face ? load3(normals, vert) : float3(0.0f),
                               masks, hide_vert);
    const float3 plane_space = to_local(p, position);
    /* #calc_local_distances. */
    float distance;
    if (plane_space.z >= 0.0f) {
      distance = p.height != 0.0f ?
                     length(float3(plane_space.x, plane_space.y, plane_space.z * (1.0f / p.height))) :
                     1.0f;
    }
    else {
      distance = p.depth != 0.0f ?
                     length(float3(plane_space.x, plane_space.y, plane_space.z * (1.0f / p.depth))) :
                     1.0f;
    }
    if (distance >= 1.0f || factor == 0.0f) {
      continue;
    }
    factor *= unit_falloff(p, distance, lut);
    if (p.use_automask != 0) {
      factor *= automask[vert];
    }
    if (p.tex.enabled != 0 && factor != 0.0f) {
      factor *= sculpt_texture_value(p.tex, tex_pixels, position);
    }
    /* #scale_factors_by_height_and_depth. */
    if (p.height != 1.0f && p.height != 0.0f && plane_space.z > 0.0f) {
      factor *= p.height;
    }
    if (p.depth != 0.0f && p.depth != 1.0f && plane_space.z < 0.0f) {
      factor *= p.depth;
    }
    /* #calc_translations: the offset is the plane's normal by the radius and strength. */
    factor *= plane_space.z;
    if (factor == 0.0f) {
      continue;
    }
    positions[vert * 3] = position.x + p.offset[0] * factor;
    positions[vert * 3 + 1] = position.y + p.offset[1] * factor;
    positions[vert * 3 + 2] = position.z + p.offset[2] * factor;
  }
}

/* Elastic Deform (#mesh_elastic_deform_brush), `kelvinlet.cc` as the CPU computes it: Formula (6)
 * for scaled radius `i` (#init_kelvinlet_grab). */
static float elastic_grab_term(constant Params &p, const float radius, const int i)
{
  const float rs = p.kv_rs[i];
  const float radius_e = precise::sqrt(radius * radius + rs * rs);
  const float radius_e3 = (radius_e * radius_e) * radius_e;
  return (precise::divide(p.kv_a - p.kv_b, radius_e) +
          precise::divide(p.kv_b * (radius * radius), radius_e3)) +
         precise::divide(p.kv_a * (rs * rs), 2.0f * radius_e3);
}

/* #kelvinlet_scale (twist false) and #kelvinlet_twist. */
static float3 elastic_scale_twist(constant Params &p, const float3 vertex_co, const float3 location,
                                  const float3 normal, const bool twist)
{
  const float3 radius_vertex = vertex_co - location;
  const float radius = precise::sqrt(radius_vertex.x * radius_vertex.x +
                                     radius_vertex.y * radius_vertex.y +
                                     radius_vertex.z * radius_vertex.z);
  const float rs0 = p.kv_rs[0];
  const float radius_e = precise::sqrt(radius * radius + rs0 * rs0);
  const float radius_e2 = radius_e * radius_e;
  const float radius_e3 = radius_e2 * radius_e;
  const float radius_e5 = (radius_e2 * radius_e2) * radius_e;
  const float u = (twist ? -p.kv_a : (2.0f * p.kv_b - p.kv_a)) * precise::divide(1.0f, radius_e3) +
                  precise::divide(3.0f * (rs0 * rs0), 2.0f * radius_e5);
  const float fade = u * p.kv_c;
  if (twist) {
    const float3 q_r = float3(normal.y * radius_vertex.z - normal.z * radius_vertex.y,
                              normal.z * radius_vertex.x - normal.x * radius_vertex.z,
                              normal.x * radius_vertex.y - normal.y * radius_vertex.x);
    return q_r * (fade * p.kv_f);
  }
  return radius_vertex * (fade * p.kv_f);
}

/* #sculpt_kelvinet_integrate. */
static float3 elastic_integrate(constant Params &p, const float3 vertex_co, const float3 location,
                                const float3 normal, const bool twist)
{
  const float3 k0 = elastic_scale_twist(p, vertex_co, location, normal, twist);
  const float3 k1 = elastic_scale_twist(p, vertex_co + k0 * 0.5f, location, normal, twist);
  const float3 k2 = elastic_scale_twist(p, vertex_co + k1 * 0.5f, location, normal, twist);
  const float3 k3 = elastic_scale_twist(p, (vertex_co + k2) - location, location, normal, twist);
  float3 r = k0;
  r += k1 * 2.0f;
  r += k2 * 2.0f;
  r += k3;
  return r * (1.0f / 6.0f);
}

/* Grab and Draw Sharp: the factor measured at the original position and normal (the stroke's undo
 * copy, at the node's slot `task.w` in the original arrays), the move added to the current
 * position (#calc_factors_common_from_orig_data_mesh). */
kernel void mesh_orig_offset(device float *positions [[buffer(0)]],
                             device const float *masks [[buffer(2)]],
                             device const uint4 *tasks [[buffer(3)]],
                             constant Params &p [[buffer(4)]],
                             constant float *lut [[buffer(5)]],
                             device const int *node_verts [[buffer(7)]],
                             device const uchar *hide_vert [[buffer(8)]],
                             device const float *orig_positions [[buffer(9)]],
                             device const float *orig_normals [[buffer(10)]],
                             device const float *automask [[buffer(17)]],
                             device const uchar *tex_pixels [[buffer(18)]],
                             uint group [[threadgroup_position_in_grid]],
                             uint local [[thread_position_in_threadgroup]],
                             uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const uint slot = task.w + i;
    const float3 orig_position = load3(orig_positions, slot);
    float3 normal = float3(0.0f);
    if (p.front_face != 0 || p.silhouette != 0) {
      normal = load3(orig_normals, slot);
    }
    float factor = base_factor(p, vert, normal, masks, hide_vert);
    const float3 location = float3(p.location[0], p.location[1], p.location[2]);
    if (p.mode == 2) {
      /* Elastic Deform (`elastic_deform.cc`, #calc_faces): no falloff; the hide and mask factor,
       * auto-masked; the Kelvinlet move of the original position (type in `elastic`; the grab
       * types scaled by `elastic_scale`, strength * 20), by the factor, added. */
      if (p.use_automask != 0) {
        factor *= automask[vert];
      }
      float3 translation;
      if (p.elastic <= 2) {
        const float3 d = location - orig_position;
        const float radius = precise::sqrt(d.x * d.x + d.y * d.y + d.z * d.z);
        const float k0 = elastic_grab_term(p, radius, 0);
        float fade;
        if (p.elastic == 0) {
          fade = k0 * p.kv_c;
        }
        else if (p.elastic == 1) {
          fade = precise::divide((k0 - elastic_grab_term(p, radius, 1)) * p.kv_c, p.kv_denom);
        }
        else {
          const float u = (p.kv_w[0] * k0 + p.kv_w[1] * elastic_grab_term(p, radius, 1)) +
                          p.kv_w[2] * elastic_grab_term(p, radius, 2);
          fade = precise::divide(u * p.kv_c, p.kv_denom);
        }
        translation = float3(p.offset[0], p.offset[1], p.offset[2]) * fade;
        translation = translation * p.elastic_scale;
      }
      else {
        translation = elastic_integrate(
            p, orig_position, location, float3(p.plane[0], p.plane[1], p.plane[2]), p.elastic == 4);
      }
      translation = translation * factor;
      positions[vert * 3] += translation.x;
      positions[vert * 3 + 1] += translation.y;
      positions[vert * 3 + 2] += translation.z;
      continue;
    }
    float distance = brush_distance(p, location, orig_position);
    const float radius = p.radius;
    if (distance >= radius) {
      continue;
    }
    if (p.hardness != 0.0f) {
      const float threshold = p.hardness * radius;
      if (p.hardness == 1.0f) {
        distance = distance < threshold ? 0.0f : radius;
      }
      else {
        const float radius_inv = 1.0f / radius;
        const float hardness_inv_rcp = 1.0f / (1.0f - p.hardness);
        distance = distance < threshold ? 0.0f :
                                          (distance * radius_inv - p.hardness) * hardness_inv_rcp * radius;
      }
    }
    if (distance >= radius || factor == 0.0f) {
      continue;
    }
    factor *= curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
    if (p.use_automask != 0) {
      factor *= automask[vert];
    }
    if (p.tex.enabled != 0 && factor != 0.0f) {
      factor *= sculpt_texture_value(p.tex, tex_pixels, orig_position);
    }
    if (p.silhouette != 0) {
      factor *= max(dot(float3(p.test_dir[0], p.test_dir[1], p.test_dir[2]), normal), 0.0f);
    }
    if (factor == 0.0f) {
      continue;
    }
    if (p.mode == 1) {
      /* Rotate (`rotate.cc`): the original position turned around the brush's location, about
       * the axis in `plane`, by the angle (in `strength`) times the factor (#math::from_rotation
       * of an axis angle, #math::transform_point), the move added. */
      const float angle = factor * p.strength;
      const float angle_sin = sin(angle);
      const float angle_cos = cos(angle);
      const float3 axis = float3(p.plane[0], p.plane[1], p.plane[2]);
      const float ico = 1.0f - angle_cos;
      const float3 nsi = axis * angle_sin;
      const float3 n012 = (axis * axis) * ico;
      const float n_01 = (axis.x * axis.y) * ico;
      const float n_02 = (axis.x * axis.z) * ico;
      const float n_12 = (axis.y * axis.z) * ico;
      const float3 col0 = float3(n012.x + angle_cos, n_01 + nsi.z, n_02 - nsi.y);
      const float3 col1 = float3(n_01 - nsi.z, n012.y + angle_cos, n_12 + nsi.x);
      const float3 col2 = float3(n_02 + nsi.y, n_12 - nsi.x, n012.z + angle_cos);
      const float3 v = orig_position - location;
      float3 rotated = float3(0.0f);
      rotated += col0 * v.x;
      rotated += col1 * v.y;
      rotated += col2 * v.z;
      const float3 translation = rotated + location - orig_position;
      positions[vert * 3] += translation.x;
      positions[vert * 3 + 1] += translation.y;
      positions[vert * 3 + 2] += translation.z;
      continue;
    }
    positions[vert * 3] += p.offset[0] * factor;
    positions[vert * 3 + 1] += p.offset[1] * factor;
    positions[vert * 3 + 2] += p.offset[2] * factor;
  }
}

/* Crease and Blob (`crease.cc`, #calc_faces): pinched toward the brush's center by strength,
 * projected off the sculpt normal (#project_translations), plus the offset. */
kernel void mesh_crease(device float *positions [[buffer(0)]],
                        device const float *normals [[buffer(1)]],
                        device const float *masks [[buffer(2)]],
                        device const uint4 *tasks [[buffer(3)]],
                        constant Params &p [[buffer(4)]],
                        constant float *lut [[buffer(5)]],
                        device const int *node_verts [[buffer(7)]],
                        device const uchar *hide_vert [[buffer(8)]],
                        device const float *automask [[buffer(17)]],
                        device const uchar *tex_pixels [[buffer(18)]],
                        uint group [[threadgroup_position_in_grid]],
                        uint local [[thread_position_in_threadgroup]],
                        uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  const float3 offset = float3(p.offset[0], p.offset[1], p.offset[2]);
  const float3 plane = float3(p.sculpt_normal[0], p.sculpt_normal[1], p.sculpt_normal[2]);
  const float len_sq = dot(plane, plane);
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const float3 position = load3(positions, vert);
    const float factor = brush_factor(p, position, vert, normals, masks, hide_vert, lut, automask, tex_pixels);
    if (factor == 0.0f) {
      continue;
    }
    float3 translation = location - position;
    translation = translation * factor;
    translation = translation * p.strength;
    if (!(len_sq < FLT_EPSILON)) {
      const float dot_factor = -(1.0f / len_sq);
      translation += plane * dot(translation, plane) * dot_factor;
    }
    translation += offset * factor;
    positions[vert * 3] = position.x + translation.x;
    positions[vert * 3 + 1] = position.y + translation.y;
    positions[vert * 3 + 2] = position.z + translation.z;
  }
}

/* Layer (`layer.cc`, #calc_faces): the factor measured at the original
 * position (front faces from the current normal), the vertex's displacement factor raised toward
 * its limit, the vertex moved to the original position plus the original normal by the height and
 * the displacement, by its factor. */
kernel void mesh_layer(device float *positions [[buffer(0)]],
                       device const float *normals [[buffer(1)]],
                       device const float *masks [[buffer(2)]],
                       device const uint4 *tasks [[buffer(3)]],
                       constant Params &p [[buffer(4)]],
                       constant float *lut [[buffer(5)]],
                       device const int *node_verts [[buffer(7)]],
                       device const uchar *hide_vert [[buffer(8)]],
                       device const float *orig_positions [[buffer(9)]],
                       device const float *orig_normals [[buffer(10)]],
                       device float *displacement [[buffer(11)]],
                       device const float *automask [[buffer(17)]],
                       device const uchar *tex_pixels [[buffer(18)]],
                       device const float *base_positions [[buffer(19)]],
                       device const float *base_normals [[buffer(20)]],
                       uint group [[threadgroup_position_in_grid]],
                       uint local [[thread_position_in_threadgroup]],
                       uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const uint slot = task.w + i;
    float factor = base_factor(p, vert, p.front_face ? load3(normals, vert) : float3(0.0f), masks,
                               hide_vert);
    const float3 orig_position = load3(orig_positions, slot);
    const float3 delta = location - orig_position;
    float distance = sqrt(dot(delta, delta));
    const float radius = p.radius;
    if (distance >= radius) {
      factor = 0.0f;
    }
    else {
      if (p.hardness != 0.0f) {
        const float threshold = p.hardness * radius;
        if (p.hardness == 1.0f) {
          distance = distance < threshold ? 0.0f : radius;
        }
        else {
          const float radius_inv = 1.0f / radius;
          const float hardness_inv_rcp = 1.0f / (1.0f - p.hardness);
          distance = distance < threshold ?
                         0.0f :
                         (distance * radius_inv - p.hardness) * hardness_inv_rcp * radius;
        }
      }
      if (distance >= radius || factor == 0.0f) {
        factor = 0.0f;
      }
      else {
        factor *= curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
        if (p.use_automask != 0) {
          factor *= automask[vert];
        }
        if (p.tex.enabled != 0 && factor != 0.0f) {
          factor *= sculpt_texture_value(p.tex, tex_pixels, load3(positions, vert));
        }
      }
    }
    /* #offset_displacement_factors (with a persistent base, inverted: #reset_displacement_factors),
     * #clamp_displacement_factors. */
    float d = displacement[vert];
    if (p.layer_persistent != 0 && p.layer_invert != 0) {
      d += abs(factor * p.strength * d) * (d > 0.0f ? -1.0f : 1.0f);
    }
    else {
      d += factor * p.strength * (1.05f - abs(d));
    }
    const float clamp_mask = p.use_mask ? 1.0f - masks[vert] : 1.0f;
    d = clamp(d, -clamp_mask, clamp_mask);
    displacement[vert] = d;
    if (factor == 0.0f) {
      continue;
    }
    /* #calc_translations (the base: the original or the persistent one). */
    const float3 position = load3(positions, vert);
    const float3 base = p.layer_persistent != 0 ? load3(base_positions, vert) : orig_position;
    const float3 base_normal = p.layer_persistent != 0 ? load3(base_normals, vert) :
                                                         load3(orig_normals, slot);
    const float3 offset = base_normal * p.layer_height * d;
    const float3 translation = (base + offset - position) * factor;
    positions[vert * 3] = position.x + translation.x;
    positions[vert * 3 + 1] = position.y + translation.y;
    positions[vert * 3 + 2] = position.z + translation.z;
  }
}

/* Snake Hook (`snake_hook.cc`, #calc_faces without the elastic mode): the grab delta (in `offset`)
 * by the factor and strength, the pinch and the rake rotation. With the rake, vertices with no
 * factor get its move too (the CPU's rounding), as on the CPU. */
kernel void mesh_snake_hook(device float *positions [[buffer(0)]],
                            device const float *normals [[buffer(1)]],
                            device const float *masks [[buffer(2)]],
                            device const uint4 *tasks [[buffer(3)]],
                            constant Params &p [[buffer(4)]],
                            constant float *lut [[buffer(5)]],
                            device const int *node_verts [[buffer(7)]],
                            device const uchar *hide_vert [[buffer(8)]],
                            device const float *automask [[buffer(17)]],
                            device const uchar *tex_pixels [[buffer(18)]],
                            uint group [[threadgroup_position_in_grid]],
                            uint local [[thread_position_in_threadgroup]],
                            uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  const float3 grab_delta = float3(p.offset[0], p.offset[1], p.offset[2]);
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const float3 position = load3(positions, vert);
    /* Elastic: the moves below at factor 1, then scaled by the Kelvinlet (no falloff). */
    const float factor = p.elastic != 0 ?
                             1.0f :
                             brush_factor(p, position, vert, normals, masks, hide_vert, lut,
                                          automask, tex_pixels) *
                                 p.strength;
    if (factor == 0.0f && p.use_rake == 0) {
      continue;
    }
    float3 translation = grab_delta * factor;
    if (p.use_pinch != 0) {
      /* #calc_pinch_influence. */
      float3 delta_pinch = position - location;
      delta_pinch += grab_delta;
      const float d = delta_pinch.x * grab_delta.x + delta_pinch.y * grab_delta.y +
                      delta_pinch.z * grab_delta.z;
      delta_pinch += grab_delta * d * p.project_inv;
      const float3 delta_pinch_init = delta_pinch;
      float pinch_fade = p.pinch * factor;
      if (p.pinch > 0.0f) {
        const float len = sqrt(delta_pinch.x * delta_pinch.x + delta_pinch.y * delta_pinch.y +
                               delta_pinch.z * delta_pinch.z);
        const float t = min(1.0f, len / p.radius);
        pinch_fade *= t * t;
      }
      delta_pinch *= (1.0f + pinch_fade);
      delta_pinch = delta_pinch_init - delta_pinch;
      translation += delta_pinch;
    }
    if (p.use_rake != 0) {
      /* #sculpt_rake_rotate: the rotation to the power of the factor (#math::pow), applied
       * (#math::transform_point) around the brush's location. */
      const float half_angle = factor * p.rake_half_angle;
      const float qw = cos(half_angle);
      const float s = sin(half_angle);
      const float qx = s * p.rake_axis[0], qy = s * p.rake_axis[1], qz = s * p.rake_axis[2];
      const float3 v = position - location;
      const float sw = -qx * v.x - qy * v.y - qz * v.z;
      const float sx = qw * v.x + qy * v.z - qz * v.y;
      const float sy = qw * v.y + qz * v.x - qx * v.z;
      const float sz = qw * v.z + qx * v.y - qy * v.x;
      float3 r;
      r.x = sw * -qx + sx * qw - sy * qz + sz * qy;
      r.y = sw * -qy + sy * qw - sz * qx + sx * qz;
      r.z = sw * -qz + sz * qw - sx * qy + sy * qx;
      r += location;
      translation += r - position;
    }
    if (p.elastic != 0) {
      /* #fill_factor_from_hide_and_mask, scaled, auto-masked; #calc_kelvinet_translation
       * (#BKE_kelvinlet_grab_triscale). */
      float elastic_factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
      if (p.use_hide_vert && hide_vert[vert] != 0) {
        elastic_factor = 0.0f;
      }
      elastic_factor *= p.elastic_scale;
      if (p.use_automask != 0) {
        elastic_factor *= automask[vert];
      }
      const float3 d = location - position;
      const float radius = precise::sqrt(d.x * d.x + d.y * d.y + d.z * d.z);
      const float radius_sq = radius * radius;
      float kelvinlet[3];
      for (int k = 0; k < 3; k++) {
        const float rs = p.kv_rs[k];
        const float re = precise::sqrt(radius_sq + rs * rs);
        const float re3 = re * re * re;
        kelvinlet[k] = precise::divide(p.kv_a - p.kv_b, re) +
                       precise::divide(p.kv_b * radius_sq, re3) +
                       precise::divide(p.kv_a * (rs * rs), 2.0f * re3);
      }
      const float u = p.kv_w[0] * kelvinlet[0] + p.kv_w[1] * kelvinlet[1] +
                      p.kv_w[2] * kelvinlet[2];
      const float fade = precise::divide(u * p.kv_c, p.kv_denom);
      translation = translation * fade;
      translation = translation * elastic_factor;
    }
    positions[vert * 3] = position.x + translation.x;
    positions[vert * 3 + 1] = position.y + translation.y;
    positions[vert * 3 + 2] = position.z + translation.z;
  }
}

/* #add_neighbor_influence. */
static void add_neighbor_influence(const float3 position, const float3 dir,
                                   const float3 neighbor_position, thread float3 &translation)
{
  const float3 neighbor_disp = neighbor_position - position;
  float length;
  const float3 neighbor_dir = normalize_cpp(neighbor_disp, length);
  if (dot(dir, neighbor_dir) > 0.0f) {
    translation += neighbor_dir * dot(dir, neighbor_disp);
  }
}

/* Relax Slide's slide (`topology_slide.cc`, #calc_faces): the factor measured at the original
 * position, the direction (mode 0 drag: `offset`; 1 pinch; 2 expand), the neighbors' influence
 * (#calc_vert_neighbors' order), into `moves` (by vertex). */
kernel void mesh_slide(device const float *positions [[buffer(0)]],
                       device const float *masks [[buffer(2)]],
                       device const uint4 *tasks [[buffer(3)]],
                       constant Params &p [[buffer(4)]],
                       constant float *lut [[buffer(5)]],
                       device float *moves [[buffer(6)]],
                       device const int *node_verts [[buffer(7)]],
                       device const uchar *hide_vert [[buffer(8)]],
                       device const int *face_offsets [[buffer(9)]],
                       device const int *corner_verts [[buffer(10)]],
                       device const int *vert_face_offsets [[buffer(11)]],
                       device const int *vert_faces [[buffer(12)]],
                       device const uchar *hide_poly [[buffer(13)]],
                       device const float *orig_positions [[buffer(14)]],
                       device const float *orig_normals [[buffer(15)]],
                       device const float *automask [[buffer(17)]],
                       device const uchar *tex_pixels [[buffer(18)]],
                       uint group [[threadgroup_position_in_grid]],
                       uint local [[thread_position_in_threadgroup]],
                       uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const uint slot = task.w + i;
    float3 translation = float3(0.0f);
    /* #calc_factors_common_from_orig_data_mesh, then the strength. */
    const float3 orig_position = load3(orig_positions, slot);
    float factor = base_factor(p, vert, p.front_face ? load3(orig_normals, slot) : float3(0.0f),
                               masks, hide_vert);
    const float3 delta = location - orig_position;
    float distance = sqrt(dot(delta, delta));
    const float radius = p.radius;
    if (distance >= radius) {
      factor = 0.0f;
    }
    else {
      if (p.hardness != 0.0f) {
        const float threshold = p.hardness * radius;
        if (p.hardness == 1.0f) {
          distance = distance < threshold ? 0.0f : radius;
        }
        else {
          const float radius_inv = 1.0f / radius;
          const float hardness_inv_rcp = 1.0f / (1.0f - p.hardness);
          distance = distance < threshold ?
                         0.0f :
                         (distance * radius_inv - p.hardness) * hardness_inv_rcp * radius;
        }
      }
      factor = (distance >= radius || factor == 0.0f) ?
                   0.0f :
                   factor * curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
      if (p.use_automask != 0) {
        factor *= automask[vert];
      }
      if (p.tex.enabled != 0 && factor != 0.0f) {
        factor *= sculpt_texture_value(p.tex, tex_pixels, orig_position);
      }
    }
    factor *= p.strength;
    if (factor != 0.0f) {
      const float3 position = load3(positions, vert);
      float3 dir;
      float length;
      if (p.mode == 1) {
        dir = normalize_cpp(location - position, length);
      }
      else if (p.mode == 2) {
        dir = normalize_cpp(position - location, length);
      }
      else {
        dir = float3(p.offset[0], p.offset[1], p.offset[2]);
      }
      const int first = vert_face_offsets[vert];
      const int last = vert_face_offsets[vert + 1];
      int listed[MAX_LISTED_NEIGHBORS];
      int count = 0;
      bool overflow = false;
      for (int f = first; f < last && !overflow; f++) {
        const int face = vert_faces[f];
        if (p.use_hide_poly && hide_poly[face] != 0) {
          continue;
        }
        const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
        for (int k = 0; k < 2; k++) {
          const int neighbor = k == 0 ? n.x : n.y;
          bool found = false;
          for (int j = count - 1; j >= 0; j--) {
            if (listed[j] == neighbor) {
              found = true;
              break;
            }
          }
          if (found) {
            continue;
          }
          if (count == MAX_LISTED_NEIGHBORS) {
            overflow = true;
            break;
          }
          listed[count++] = neighbor;
        }
      }
      float3 influence = float3(0.0f);
      if (!overflow) {
        for (int j = 0; j < count; j++) {
          add_neighbor_influence(position, dir, load3(positions, uint(listed[j])), influence);
        }
      }
      else {
        for (int f = first; f < last; f++) {
          const int face = vert_faces[f];
          if (p.use_hide_poly && hide_poly[face] != 0) {
            continue;
          }
          const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
          if (!neighbor_seen(n.x, int(vert), first, f, face_offsets, corner_verts, vert_faces,
                             hide_poly, p.use_hide_poly))
          {
            add_neighbor_influence(position, dir, load3(positions, uint(n.x)), influence);
          }
          if (n.y != n.x && !neighbor_seen(n.y, int(vert), first, f, face_offsets, corner_verts,
                                           vert_faces, hide_poly, p.use_hide_poly))
          {
            add_neighbor_influence(position, dir, load3(positions, uint(n.y)), influence);
          }
        }
      }
      translation = influence * factor;
    }
    moves[vert * 3] = translation.x;
    moves[vert * 3 + 1] = translation.y;
    moves[vert * 3 + 2] = translation.z;
  }
}

/* The original positions put back (#restore_position_from_undo_step): a node's own vertices from
 * its slot `w` in the original arrays. */
kernel void mesh_restore(device float *positions [[buffer(0)]],
                         device const uint4 *tasks [[buffer(3)]],
                         device const int *node_verts [[buffer(7)]],
                         device const float *orig_positions [[buffer(9)]],
                         uint group [[threadgroup_position_in_grid]],
                         uint local [[thread_position_in_threadgroup]],
                         uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const uint slot = task.w + i;
    positions[vert * 3] = orig_positions[slot * 3];
    positions[vert * 3 + 1] = orig_positions[slot * 3 + 1];
    positions[vert * 3 + 2] = orig_positions[slot * 3 + 2];
  }
}

/* Scrape Multiplane (`multiplane_scrape.cc`, #calc_faces): the side of the stroke picks one of two
 * planes (`plane` and `plane2`); the factor from the stretched distance in the brush's space; the
 * move to the plane, trimmed. */
kernel void mesh_multiplane(device float *positions [[buffer(0)]],
                            device const float *normals [[buffer(1)]],
                            device const float *masks [[buffer(2)]],
                            device const uint4 *tasks [[buffer(3)]],
                            constant Params &p [[buffer(4)]],
                            constant float *lut [[buffer(5)]],
                            device const int *node_verts [[buffer(7)]],
                            device const uchar *hide_vert [[buffer(8)]],
                            device const float *automask [[buffer(17)]],
                            uint group [[threadgroup_position_in_grid]],
                            uint local [[thread_position_in_threadgroup]],
                            uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  const float radius = p.radius;
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const float3 position = load3(positions, vert);
    float factor = base_factor(p, vert, p.front_face ? load3(normals, vert) : float3(0.0f), masks,
                               hide_vert);
    /* #auto_mask::calc_vert_factors comes before the distances here. */
    if (p.use_automask != 0) {
      factor *= automask[vert];
    }
    const float3 delta = location - position;
    if (sqrt(dot(delta, delta)) >= radius) {
      continue;
    }
    const float3 local_position = to_local(p, position);
    const bool second = local_position.x <= 0.0f;
    const float4 plane = second ? float4(p.plane2[0], p.plane2[1], p.plane2[2], p.plane2[3]) :
                                  float4(p.plane[0], p.plane[1], p.plane[2], p.plane[3]);
    const float side = position.x * plane.x + position.y * plane.y + position.z * plane.z +
                       plane.w;
    if (p.use_side_filter != 0 && side <= 0.0f) {
      factor = 0.0f;
    }
    /* #calc_distances. */
    const float3 stretched = float3(local_position.x, local_position.y * 2.0f, local_position.z);
    float distance = sqrt(stretched.x * stretched.x + stretched.y * stretched.y +
                          stretched.z * stretched.z);
    if (distance >= radius) {
      continue;
    }
    if (p.hardness != 0.0f) {
      const float threshold = p.hardness * radius;
      if (p.hardness == 1.0f) {
        distance = distance < threshold ? 0.0f : radius;
      }
      else {
        const float radius_inv = 1.0f / radius;
        const float hardness_inv_rcp = 1.0f / (1.0f - p.hardness);
        distance = distance < threshold ?
                       0.0f :
                       (distance * radius_inv - p.hardness) * hardness_inv_rcp * radius;
      }
    }
    if (distance >= radius || factor == 0.0f) {
      continue;
    }
    factor *= curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
    /* #calc_translations: #closest_to_plane_normalized_v3. */
    const float3 closest = float3(position.x + plane.x * -side,
                                  position.y + plane.y * -side,
                                  position.z + plane.z * -side);
    float3 translation = closest - position;
    /* #filter_plane_trim_limit_factors. */
    if (p.use_plane_trim != 0 && dot(translation, translation) > p.trim_limit_sq) {
      factor = 0.0f;
    }
    factor *= p.strength;
    if (factor == 0.0f) {
      continue;
    }
    translation = translation * factor;
    positions[vert * 3] = position.x + translation.x;
    positions[vert * 3 + 1] = position.y + translation.y;
    positions[vert * 3 + 2] = position.z + translation.z;
  }
}

/* The Mask brush (`mask.cc`, #calc_faces): the factor (hide, front faces, distance, hardness, the
 * curve; the mask itself isn't part of it), then each mask value raised toward 1 (strength > 0,
 * by 1 - mask) or lowered (by the mask), clamped. `masks` is written. */
kernel void mesh_mask(device const float *positions [[buffer(0)]],
                      device const float *normals [[buffer(1)]],
                      device float *masks [[buffer(2)]],
                      device const uint4 *tasks [[buffer(3)]],
                      constant Params &p [[buffer(4)]],
                      constant float *lut [[buffer(5)]],
                      device const int *node_verts [[buffer(7)]],
                      device const uchar *hide_vert [[buffer(8)]],
                      device const float *automask [[buffer(17)]],
                      device const uchar *tex_pixels [[buffer(18)]],
                      uint group [[threadgroup_position_in_grid]],
                      uint local [[thread_position_in_threadgroup]],
                      uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    /* `p.use_mask` is 0 here: #fill_factor_from_hide. */
    const float factor = brush_factor(p, load3(positions, vert), vert, normals, masks, hide_vert,
                                      lut, automask, tex_pixels);
    const float mask = masks[vert];
    const float current = p.strength > 0.0f ? 1.0f - mask : mask;
    /* #apply_factors, #clamp_mask. */
    float new_mask = mask;
    new_mask += factor * current * p.strength;
    masks[vert] = clamp(new_mask, 0.0f, 1.0f);
  }
}

/* #bke::attribute_math::mix_indices of `values` (one float per vertex) over the vertex's neighbors as
 * #calc_vert_neighbors lists them (#neighbor_average_counted's order); 0 without neighbors. */
static float neighbor_average_scalar(const uint vert, device const float *values,
                                     device const int *face_offsets,
                                     device const int *corner_verts,
                                     device const int *vert_face_offsets,
                                     device const int *vert_faces, device const uchar *hide_poly,
                                     const int use_hide_poly)
{
  const int first = vert_face_offsets[vert];
  const int last = vert_face_offsets[vert + 1];
  int listed[MAX_LISTED_NEIGHBORS];
  int count = 0;
  bool overflow = false;
  for (int i = first; i < last && !overflow; i++) {
    const int face = vert_faces[i];
    if (use_hide_poly && hide_poly[face] != 0) {
      continue;
    }
    const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
    for (int s = 0; s < 2; s++) {
      const int neighbor = s == 0 ? n.x : n.y;
      bool found = false;
      for (int k = count - 1; k >= 0; k--) {
        if (listed[k] == neighbor) {
          found = true;
          break;
        }
      }
      if (found) {
        continue;
      }
      if (count == MAX_LISTED_NEIGHBORS) {
        overflow = true;
        break;
      }
      listed[count++] = neighbor;
    }
  }
  if (!overflow) {
    /* (`math::rcp` of 0 is inf; with no neighbors the loop adds nothing: 0.) */
    const float weight = precise::divide(1.0f, float(count));
    float accum = 0.0f;
    for (int k = 0; k < count; k++) {
      accum += values[listed[k]] * weight;
    }
    return accum;
  }
  count = 0;
  for (int i = first; i < last; i++) {
    const int face = vert_faces[i];
    if (use_hide_poly && hide_poly[face] != 0) {
      continue;
    }
    const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
    if (!neighbor_seen(n.x, int(vert), first, i, face_offsets, corner_verts, vert_faces, hide_poly,
                       use_hide_poly))
    {
      count++;
    }
    if (n.y != n.x && !neighbor_seen(n.y, int(vert), first, i, face_offsets, corner_verts,
                                     vert_faces, hide_poly, use_hide_poly))
    {
      count++;
    }
  }
  const float weight = precise::divide(1.0f, float(count));
  float accum = 0.0f;
  for (int i = first; i < last; i++) {
    const int face = vert_faces[i];
    if (use_hide_poly && hide_poly[face] != 0) {
      continue;
    }
    const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
    if (!neighbor_seen(n.x, int(vert), first, i, face_offsets, corner_verts, vert_faces, hide_poly,
                       use_hide_poly))
    {
      accum += values[n.x] * weight;
    }
    if (n.y != n.x && !neighbor_seen(n.y, int(vert), first, i, face_offsets, corner_verts,
                                     vert_faces, hide_poly, use_hide_poly))
    {
      accum += values[n.y] * weight;
    }
  }
  return accum;
}

/* Smooth Mask, one iteration's first half (`smooth_mask.cc`, #do_smooth_brush_mesh): each vertex's
 * neighbors' average mask (#smooth::neighbor_data_average_mesh), into `averages` (by vertex). */
kernel void mesh_smooth_mask_average(device const float *masks [[buffer(2)]],
                                     device const uint4 *tasks [[buffer(3)]],
                                     constant Params &p [[buffer(4)]],
                                     device float *averages [[buffer(6)]],
                                     device const int *node_verts [[buffer(7)]],
                                     device const int *face_offsets [[buffer(9)]],
                                     device const int *corner_verts [[buffer(10)]],
                                     device const int *vert_face_offsets [[buffer(11)]],
                                     device const int *vert_faces [[buffer(12)]],
                                     device const uchar *hide_poly [[buffer(13)]],
                                     uint group [[threadgroup_position_in_grid]],
                                     uint local [[thread_position_in_threadgroup]],
                                     uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    averages[vert] = neighbor_average_scalar(vert, masks, face_offsets, corner_verts,
                                             vert_face_offsets, vert_faces, hide_poly,
                                             p.use_hide_poly);
  }
}

/* Smooth Mask, the second half (#apply_masks_faces): the factor (hide, front face, falloff,
 * auto-masking) times the iteration's strength; the mask toward the average by it
 * (#mask::mix_new_masks), clamped (#mask::clamp_mask), every vertex. (No texture: on the CPU.) */
kernel void mesh_smooth_mask_apply(device const float *positions [[buffer(0)]],
                                   device const float *normals [[buffer(1)]],
                                   device float *masks [[buffer(2)]],
                                   device const uint4 *tasks [[buffer(3)]],
                                   constant Params &p [[buffer(4)]],
                                   constant float *lut [[buffer(5)]],
                                   device const float *averages [[buffer(6)]],
                                   device const int *node_verts [[buffer(7)]],
                                   device const uchar *hide_vert [[buffer(8)]],
                                   device const float *automask [[buffer(17)]],
                                   device const uchar *tex_pixels [[buffer(18)]],
                                   uint group [[threadgroup_position_in_grid]],
                                   uint local [[thread_position_in_threadgroup]],
                                   uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    /* `p.use_mask` is 0 here: #fill_factor_from_hide. */
    float factor = brush_factor(p, load3(positions, vert), vert, normals, masks, hide_vert, lut,
                                automask, tex_pixels);
    factor *= p.strength;
    float mask = masks[vert];
    mask += (averages[vert] - mask) * factor;
    masks[vert] = clamp(mask, 0.0f, 1.0f);
  }
}

/* #bke::mesh::face_center_calc. */
static float3 face_center(const int start, const int size, device const float *positions,
                          device const int *corner_verts)
{
  if (size == 3) {
    const float3 a = load3(positions, uint(corner_verts[start]));
    const float3 b = load3(positions, uint(corner_verts[start + 1]));
    const float3 c = load3(positions, uint(corner_verts[start + 2]));
    return float3(precise::divide(a.x + b.x + c.x, 3.0f),
                  precise::divide(a.y + b.y + c.y, 3.0f),
                  precise::divide(a.z + b.z + c.z, 3.0f));
  }
  if (size == 4) {
    const float3 a = load3(positions, uint(corner_verts[start]));
    const float3 b = load3(positions, uint(corner_verts[start + 1]));
    const float3 c = load3(positions, uint(corner_verts[start + 2]));
    const float3 d = load3(positions, uint(corner_verts[start + 3]));
    return float3(precise::divide(a.x + b.x + c.x + d.x, 4.0f),
                  precise::divide(a.y + b.y + c.y + d.y, 4.0f),
                  precise::divide(a.z + b.z + c.z + d.z, 4.0f));
  }
  const float w = precise::divide(1.0f, float(size));
  float3 center = float3(0.0f);
  for (int i = 0; i < size; i++) {
    center += load3(positions, uint(corner_verts[start + i])) * w;
  }
  return center;
}

/* Draw Face Sets (`draw_face_sets.cc`, #calc_faces): per face of the dab's nodes (tasks: start in
 * `node_faces`, count), the factor from the face's hide and mean mask
 * (#face_set::fill_factor_from_hide_and_mask), the falloff at its center, times the strength; the
 * stroke's face set where it is over #face_set::FACE_SET_MIN_FADE. (Front face, auto-masking and
 * textures: on the CPU.) */
kernel void mesh_face_set(device const float *positions [[buffer(0)]],
                          device const float *masks [[buffer(2)]],
                          device const uint4 *tasks [[buffer(3)]],
                          constant Params &p [[buffer(4)]],
                          constant float *lut [[buffer(5)]],
                          device int *face_sets [[buffer(6)]],
                          device const int *node_faces [[buffer(7)]],
                          device const uchar *hide_poly [[buffer(8)]],
                          device const int *face_offsets [[buffer(9)]],
                          device const int *corner_verts [[buffer(10)]],
                          uint group [[threadgroup_position_in_grid]],
                          uint local [[thread_position_in_threadgroup]],
                          uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const int face = node_faces[task.x + i];
    const int start = face_offsets[face];
    const int size = face_offsets[face + 1] - start;
    float factor = 1.0f;
    if (p.use_mask) {
      const float inv_size = precise::divide(1.0f, float(size));
      float sum = 0.0f;
      for (int c = 0; c < size; c++) {
        sum += masks[corner_verts[start + c]];
      }
      factor = 1.0f - sum * inv_size;
    }
    if (p.use_hide_poly && hide_poly[face] != 0) {
      factor = 0.0f;
    }
    const float3 center = face_center(start, size, positions, corner_verts);
    /* As #brush_factor from the distance on. */
    const float3 location = float3(p.location[0], p.location[1], p.location[2]);
    float distance = brush_distance(p, location, center);
    const float radius = p.radius;
    if (distance >= radius) {
      continue;
    }
    if (p.hardness != 0.0f) {
      const float threshold = p.hardness * radius;
      if (p.hardness == 1.0f) {
        distance = distance < threshold ? 0.0f : radius;
      }
      else {
        const float radius_inv = 1.0f / radius;
        const float hardness_inv_rcp = 1.0f / (1.0f - p.hardness);
        distance = distance < threshold ? 0.0f :
                                          (distance * radius_inv - p.hardness) * hardness_inv_rcp * radius;
      }
    }
    if (distance >= radius || factor == 0.0f) {
      continue;
    }
    factor *= curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
    factor *= p.strength;
    if (factor > 0.05f) {
      face_sets[face] = p.face_set_id;
    }
  }
}

/* A node's mask flags (#node_update_mask_mesh: all its vertices): fully masked (all 1), fully
 * unmasked (all <= 0), 2 values a node. */
kernel void mesh_mask_flags(device const float *masks [[buffer(2)]],
                            device const uint4 *tasks [[buffer(3)]],
                            device uint *flags [[buffer(6)]],
                            device const int *node_verts [[buffer(7)]],
                            uint group [[threadgroup_position_in_grid]],
                            uint local [[thread_position_in_threadgroup]],
                            uint threads [[threads_per_threadgroup]],
                            uint simd_lane [[thread_index_in_simdgroup]],
                            uint simd_group [[simdgroup_index_in_threadgroup]],
                            uint simd_groups [[simdgroups_per_threadgroup]])
{
  threadgroup uint group_masked[32];
  threadgroup uint group_unmasked[32];
  const uint4 task = tasks[group];
  uint masked = 1, unmasked = 1;
  for (uint i = local; i < task.z; i += threads) {
    const float mask = masks[uint(node_verts[task.x + i])];
    masked &= mask == 1.0f ? 1u : 0u;
    unmasked &= mask <= 0.0f ? 1u : 0u;
  }
  masked = simd_and(masked);
  unmasked = simd_and(unmasked);
  if (simd_lane == 0) {
    group_masked[simd_group] = masked;
    group_unmasked[simd_group] = unmasked;
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (local == 0) {
    for (uint g = 1; g < simd_groups; g++) {
      masked &= group_masked[g];
      unmasked &= group_unmasked[g];
    }
    flags[group * 2] = masked;
    flags[group * 2 + 1] = unmasked;
  }
}

/* #fill_factor_from_hide_and_mask for a vertex. */
static float hide_mask_factor(constant Params &p, const uint vert, device const float *masks,
                              device const uchar *hide_vert)
{
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.use_hide_vert && hide_vert[vert] != 0) {
    factor = 0.0f;
  }
  return factor;
}

/* #BLI_hash_int_2d. */
static uint hash_int_2d(const uint kx, const uint ky)
{
  uint a, b, c;
  a = b = c = 0xdeadbeefu + (2u << 2) + 13u;
  a += kx;
  b += ky;
  c ^= b; c -= (b << 14) | (b >> 18);
  a ^= c; a -= (c << 11) | (c >> 21);
  b ^= a; b -= (a << 25) | (a >> 7);
  c ^= b; c -= (b << 16) | (b >> 16);
  a ^= c; a -= (c << 4) | (c >> 28);
  b ^= a; b -= (a << 14) | (a >> 18);
  c ^= b; c -= (b << 24) | (b >> 8);
  return c;
}

/* Mesh Filter Inflate (mode 0) and Scale (mode 1) (`sculpt_filter_mesh.cc`, #calc_inflate_filter,
 * #calc_scale_filter): the factor from hide and mask times the strength; the move: the original
 * normal (Inflate) or the original position (Scale) by the factor. */
kernel void mesh_filter(device float *positions [[buffer(0)]],
                        device const float *masks [[buffer(2)]],
                        device const uint4 *tasks [[buffer(3)]],
                        constant Params &p [[buffer(4)]],
                        device const int *node_verts [[buffer(7)]],
                        device const uchar *hide_vert [[buffer(8)]],
                        device const float *orig_positions [[buffer(9)]],
                        device const float *orig_normals [[buffer(10)]],
                        device const float *detail_directions [[buffer(15)]],
                        uint group [[threadgroup_position_in_grid]],
                        uint local [[thread_position_in_threadgroup]],
                        uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    float factor = hide_mask_factor(p, vert, masks, hide_vert);
    factor *= p.strength;
    if (factor == 0.0f) {
      continue;
    }
    const uint slot = task.w + i;
    float3 translation;
    if (p.mode == 2) {
      /* Sphere (#calc_sphere_translations): the midpoint of the normalized position and the
       * negated position, by the factor's size. */
      const float3 position = load3(positions, vert);
      float length;
      const float3 normalized = normalize_cpp(position, length);
      translation = ((normalized + (-position)) * 0.5f) * abs(factor);
    }
    else if (p.mode == 3) {
      /* Random (#randomize_factors): the factor by a hash of the position's bits and the seed,
       * then along the original normal. */
      const float3 position = load3(positions, vert);
      const uint hash = hash_int_2d(as_type<uint>(position.x), as_type<uint>(position.y)) ^
                        hash_int_2d(as_type<uint>(position.z), uint(p.random_seed));
      factor *= (float(hash) * (1.0f / 4294967296.0f) - 0.5f);
      translation = load3(orig_normals, slot) * factor;
    }
    else if (p.mode == 4) {
      /* Enhance Details (#calc_enhance_details_filter): the filter cache's detail direction by the
       * factor (the strength is -|strength|). */
      translation = load3(detail_directions, vert) * factor;
    }
    else {
      const float3 base = p.mode == 0 ? load3(orig_normals, slot) : load3(orig_positions, slot);
      translation = base * factor;
    }
    positions[vert * 3] += translation.x;
    positions[vert * 3 + 1] += translation.y;
    positions[vert * 3 + 2] += translation.z;
  }
}

/* Mesh Filter Smooth (#calc_smooth_filter): the factor from hide and mask times the strength,
 * clamped to -1..1; the move toward the neighbors' average (relative to the original position
 * when `use_original`, then less the move so far), into `moves`. */
kernel void mesh_filter_smooth(device const float *positions [[buffer(0)]],
                               device const float *masks [[buffer(2)]],
                               device const uint4 *tasks [[buffer(3)]],
                               constant Params &p [[buffer(4)]],
                               device float *moves [[buffer(6)]],
                               device const int *node_verts [[buffer(7)]],
                               device const uchar *hide_vert [[buffer(8)]],
                               device const int *face_offsets [[buffer(9)]],
                               device const int *corner_verts [[buffer(10)]],
                               device const int *vert_face_offsets [[buffer(11)]],
                               device const int *vert_faces [[buffer(12)]],
                               device const uchar *hide_poly [[buffer(13)]],
                               device const float *orig_positions [[buffer(14)]],
                               uint group [[threadgroup_position_in_grid]],
                               uint local [[thread_position_in_threadgroup]],
                               uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    float factor = hide_mask_factor(p, vert, masks, hide_vert);
    factor *= p.strength;
    factor = clamp(factor, -1.0f, 1.0f);
    float3 translation = float3(0.0f);
    if (factor != 0.0f) {
      const float3 position = load3(positions, vert);
      const float3 average = neighbor_average(vert, position, positions, face_offsets,
                                              corner_verts, vert_face_offsets, vert_faces,
                                              hide_poly, p.use_hide_poly);
      if (p.use_original != 0) {
        const float3 orig_position = load3(orig_positions, task.w + i);
        translation = (average - orig_position) * factor;
        /* #reset_translations_to_original. */
        translation -= position - orig_position;
      }
      else {
        translation = (average - position) * factor;
      }
    }
    moves[vert * 3] = translation.x;
    moves[vert * 3 + 1] = translation.y;
    moves[vert * 3 + 2] = translation.z;
  }
}

/* The sum over the vertex's neighbors, in #calc_vert_neighbors' order, of (the neighbor's
 * position - `position`) * its sharpen factor (#calc_sharpen_filter's `disp_sharpen`). */
static float3 sharpen_neighbor_sum(const uint vert, const float3 position,
                                   device const float *positions,
                                   device const float *sharpen_factors,
                                   device const int *face_offsets, device const int *corner_verts,
                                   device const int *vert_face_offsets,
                                   device const int *vert_faces, device const uchar *hide_poly,
                                   const int use_hide_poly)
{
  const int first = vert_face_offsets[vert];
  const int last = vert_face_offsets[vert + 1];
  int listed[MAX_LISTED_NEIGHBORS];
  int count = 0;
  bool overflow = false;
  for (int i = first; i < last && !overflow; i++) {
    const int face = vert_faces[i];
    if (use_hide_poly && hide_poly[face] != 0) {
      continue;
    }
    const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
    for (int s = 0; s < 2; s++) {
      const int neighbor = s == 0 ? n.x : n.y;
      bool found = false;
      for (int k = count - 1; k >= 0; k--) {
        if (listed[k] == neighbor) {
          found = true;
          break;
        }
      }
      if (found) {
        continue;
      }
      if (count == MAX_LISTED_NEIGHBORS) {
        overflow = true;
        break;
      }
      listed[count++] = neighbor;
    }
  }
  float3 sum = float3(0.0f);
  if (!overflow) {
    for (int k = 0; k < count; k++) {
      float3 disp = load3(positions, uint(listed[k])) - position;
      disp *= sharpen_factors[listed[k]];
      sum += disp;
    }
    return sum;
  }
  /* Many neighbors: walk the faces again (no list), in the same order. */
  for (int i = first; i < last; i++) {
    const int face = vert_faces[i];
    if (use_hide_poly && hide_poly[face] != 0) {
      continue;
    }
    const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
    if (!neighbor_seen(n.x, int(vert), first, i, face_offsets, corner_verts, vert_faces, hide_poly,
                       use_hide_poly))
    {
      float3 disp = load3(positions, uint(n.x)) - position;
      disp *= sharpen_factors[n.x];
      sum += disp;
    }
    if (n.y != n.x && !neighbor_seen(n.y, int(vert), first, i, face_offsets, corner_verts,
                                     vert_faces, hide_poly, use_hide_poly))
    {
      float3 disp = load3(positions, uint(n.y)) - position;
      disp *= sharpen_factors[n.y];
      sum += disp;
    }
  }
  return sum;
}

/* Mesh Filter Sharpen (#calc_sharpen_filter): the factor from hide and mask times the strength,
 * clamped to 0..0.5; the move: the neighbors' displacements by their sharpen factors, by 1 less
 * the vertex's own, plus the move toward the neighbors' average by the smooth ratio and the
 * factor squared, plus the detail direction by the intensify strength; into `moves`. */
kernel void mesh_filter_sharpen(device const float *positions [[buffer(0)]],
                                device const float *masks [[buffer(2)]],
                                device const uint4 *tasks [[buffer(3)]],
                                constant Params &p [[buffer(4)]],
                                device float *moves [[buffer(6)]],
                                device const int *node_verts [[buffer(7)]],
                                device const uchar *hide_vert [[buffer(8)]],
                                device const int *face_offsets [[buffer(9)]],
                                device const int *corner_verts [[buffer(10)]],
                                device const int *vert_face_offsets [[buffer(11)]],
                                device const int *vert_faces [[buffer(12)]],
                                device const uchar *hide_poly [[buffer(13)]],
                                device const float *sharpen_factors [[buffer(14)]],
                                device const float *detail_directions [[buffer(15)]],
                                uint group [[threadgroup_position_in_grid]],
                                uint local [[thread_position_in_threadgroup]],
                                uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    float factor = hide_mask_factor(p, vert, masks, hide_vert);
    factor *= p.strength;
    /* #clamp_factors (std::clamp). */
    factor = factor < 0.0f ? 0.0f : (factor > 0.5f ? 0.5f : factor);
    float3 translation = float3(0.0f);
    if (factor != 0.0f) {
      const float3 position = load3(positions, vert);
      const float own = sharpen_factors[vert];
      float3 disp_sharpen = sharpen_neighbor_sum(vert, position, positions, sharpen_factors,
                                                 face_offsets, corner_verts, vert_face_offsets,
                                                 vert_faces, hide_poly, p.use_hide_poly);
      disp_sharpen *= (1.0f - own);
      translation = disp_sharpen;
      /* #calc_sharpen_detail_translations. */
      const float3 smooth_position = neighbor_average(vert, position, positions, face_offsets,
                                                      corner_verts, vert_face_offsets,
                                                      vert_faces, hide_poly, p.use_hide_poly);
      float3 disp_avg = smooth_position - position;
      disp_avg = disp_avg * p.sharpen_ratio * (own * own);
      translation += disp_avg;
      if (p.sharpen_intensify > 0.0f) {
        const float3 detail_strength = load3(detail_directions, vert);
        translation += detail_strength * -p.sharpen_intensify * own;
      }
      translation = translation * factor;
    }
    moves[vert * 3] = translation.x;
    moves[vert * 3 + 1] = translation.y;
    moves[vert * 3 + 2] = translation.z;
  }
}

struct AreaParams {
  float location[3];
  float position_radius_sq;
  float view_normal[3];
  float normal_radius_sq;
  float position_radius_inv;
  float normal_radius_inv;
  int use_center;
  int use_normal;
  int use_hide_vert;
  int pad[3];
};

static float area_weight(const float distance, const float radius_inv)
{
  const float p = 1.0f - distance * radius_inv;
  return clamp(3.0f * p * p - 2.0f * p * p * p, 0.0f, 1.0f);
}

/* The brush's area sample (#calc_area_normal_and_center_node_mesh), summed by node: 16 floats a
 * node (the weighted positions facing the view and not, their counts, then the same for the
 * normals). A task with `z` = 1 reads the original arrays at slot `w`. */
kernel void mesh_area(device const float *positions [[buffer(0)]],
                      device const float *normals [[buffer(1)]],
                      device const uint4 *tasks [[buffer(3)]],
                      constant AreaParams &p [[buffer(4)]],
                      device float *sums [[buffer(6)]],
                      device const int *node_verts [[buffer(7)]],
                      device const uchar *hide_vert [[buffer(8)]],
                      device const float *orig_positions [[buffer(9)]],
                      device const float *orig_normals [[buffer(10)]],
                      uint group [[threadgroup_position_in_grid]],
                      uint local [[thread_position_in_threadgroup]],
                      uint threads [[threads_per_threadgroup]],
                      uint simd_lane [[thread_index_in_simdgroup]],
                      uint simd_group [[simdgroup_index_in_threadgroup]],
                      uint simd_groups [[simdgroups_per_threadgroup]])
{
  threadgroup float group_sums[32][16];
  float values[16];
  for (int k = 0; k < 16; k++) {
    values[k] = 0.0f;
  }
  const uint4 task = tasks[group];
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    if (p.use_hide_vert != 0 && hide_vert[vert] != 0) {
      continue;
    }
    const float3 position = task.z != 0 ? load3(orig_positions, task.w + i) : load3(positions, vert);
    const float3 delta = location - position;
    const float distance_sq = dot(delta, delta);
    const bool needs_normal = p.use_normal != 0 && distance_sq <= p.normal_radius_sq;
    const bool needs_center = p.use_center != 0 && distance_sq <= p.position_radius_sq;
    if (!needs_normal && !needs_center) {
      continue;
    }
    const float3 normal = task.z != 0 ? load3(orig_normals, task.w + i) : load3(normals, vert);
    const float distance = sqrt(distance_sq);
    const int flip = dot(view_normal, normal) <= 0.0f ? 1 : 0;
    if (needs_center) {
      const float afactor = area_weight(distance, p.position_radius_inv);
      const float3 co = location + (position - location) * (1.0f - afactor);
      values[flip * 3] += co.x;
      values[flip * 3 + 1] += co.y;
      values[flip * 3 + 2] += co.z;
      values[6 + flip] += 1.0f;
    }
    if (needs_normal) {
      const float3 no = normal * area_weight(distance, p.normal_radius_inv);
      values[8 + flip * 3] += no.x;
      values[8 + flip * 3 + 1] += no.y;
      values[8 + flip * 3 + 2] += no.z;
      values[14 + flip] += 1.0f;
    }
  }
  for (int k = 0; k < 16; k++) {
    values[k] = simd_sum(values[k]);
  }
  if (simd_lane == 0) {
    for (int k = 0; k < 16; k++) {
      group_sums[simd_group][k] = values[k];
    }
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (local < 16) {
    float total = 0.0f;
    for (uint g = 0; g < simd_groups; g++) {
      total += group_sums[g][local];
    }
    sums[group * 16 + local] = total;
  }
}

/* A fused plane dab (#mesh_plane_fused_dab): the brush's plane, made between the area sample and
 * the brush pass of one submission. */
struct FusedParams {
  /* #tilt_apply_to_normal's: the object's matrices (3x3, by column), the tilt's rotations. */
  float object_to_world[9];
  float world_to_object[9];
  float axis_1[3];
  float angle_1;
  float axis_2[3];
  float angle_2;
  /* The sample's location (its center when nothing was sampled), the brush radius. */
  float location[3];
  float radius;
  /* The plane's displacement along its normal, by the cache's scale. */
  float scale[3];
  float displace;
  float grab_delta[3];
  /* The Plane brush: its strength. Clay Strips: the stroke's. */
  float strength;
  float tip_scale_x;
  int flip;
  /* 0: the Plane brush, 1: Clay Strips, 2: Clay. */
  int kind;
  uint task_count;
};

static float3 fused_mat3_mul(constant float *m, const float3 v)
{
  float3 r = float3(m[0], m[1], m[2]) * v.x;
  r += float3(m[3], m[4], m[5]) * v.y;
  r += float3(m[6], m[7], m[8]) * v.z;
  return r;
}

/* #math::rotate_direction_around_axis. */
static float3 fused_rotate_direction(const float3 direction, const float3 axis, const float angle)
{
  const float eps = 1.1920929e-7f;
  if (angle == 0.0f ||
      (abs(direction.x) <= eps && abs(direction.y) <= eps && abs(direction.z) <= eps))
  {
    return direction;
  }
  const float3 axis_scaled = axis *
                             (direction.x * axis.x + direction.y * axis.y + direction.z * axis.z);
  const float3 diff = direction - axis_scaled;
  const float3 c = cross_v3(axis, diff);
  return axis_scaled + diff * cos(angle) + c * sin(angle);
}

/* The plane from the sample's node sums of #mesh_area (#calc_area_normal_and_center's end, then
 * what the brush makes of it: `plane.cc` #do_plane_brush, `clay_strips.cc`
 * #clay_strips::calc_node_mask and #calc_local_matrix, `clay.cc` #do_clay_brush), written into
 * the brush pass's parameters `bp` (its space or test plane, its offset), which the next dispatch
 * reads. `result`: the sample's normal (0..2), whether the brush has a plane to work with (3), the
 * sample's center (4..6). One threadgroup. */
kernel void mesh_fused_plane(device const float *sums [[buffer(0)]],
                             constant FusedParams &fp [[buffer(1)]],
                             device Params &bp [[buffer(2)]],
                             device float *result [[buffer(3)]],
                             uint local [[thread_position_in_threadgroup]],
                             uint threads [[threads_per_threadgroup]],
                             uint simd_lane [[thread_index_in_simdgroup]],
                             uint simd_group [[simdgroup_index_in_threadgroup]],
                             uint simd_groups [[simdgroups_per_threadgroup]])
{
  threadgroup float partial[32][16];
  float acc[16], comp[16];
  for (int k = 0; k < 16; k++) {
    acc[k] = 0.0f;
    comp[k] = 0.0f;
  }
  /* Compensated sums of the nodes' 16 floats. */
  for (uint t = local; t < fp.task_count; t += threads) {
    for (int k = 0; k < 16; k++) {
      const float v = sums[t * 16 + k] - comp[k];
      const float sum = acc[k] + v;
      comp[k] = (sum - acc[k]) - v;
      acc[k] = sum;
    }
  }
  for (int k = 0; k < 16; k++) {
    acc[k] = simd_sum(acc[k]);
  }
  if (simd_lane == 0) {
    for (int k = 0; k < 16; k++) {
      partial[simd_group][k] = acc[k];
    }
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (local != 0) {
    return;
  }
  float total[16];
  for (int k = 0; k < 16; k++) {
    total[k] = 0.0f;
    for (uint g = 0; g < simd_groups; g++) {
      total[k] += partial[g][k];
    }
  }
  const float3 location = float3(fp.location[0], fp.location[1], fp.location[2]);
  const float3 scale = float3(fp.scale[0], fp.scale[1], fp.scale[2]);
  /* The center: the first side with positions, or the location. */
  float3 area_co = location;
  for (int side = 0; side < 2; side++) {
    const float count = total[6 + side];
    if (count != 0.0f) {
      area_co = float3(total[side * 3], total[side * 3 + 1], total[side * 3 + 2]) *
                precise::divide(1.0f, count);
      break;
    }
  }
  /* The normal: the first side's that normalizes (#normalize_v3_v3). */
  float3 area_no = float3(0.0f);
  for (int side = 0; side < 2; side++) {
    area_no = normalize_v3_c(
        float3(total[8 + side * 3], total[9 + side * 3], total[10 + side * 3]));
    if (area_no.x != 0.0f || area_no.y != 0.0f || area_no.z != 0.0f) {
      break;
    }
  }
  result[0] = area_no.x;
  result[1] = area_no.y;
  result[2] = area_no.z;
  result[4] = area_co.x;
  result[5] = area_co.y;
  result[6] = area_co.z;
  if (fp.kind == 2) {
    /* Clay: the test plane through the location moved along the normal
     * (#plane_from_point_normal_v3). */
    float3 moved = area_no * scale;
    moved = moved * fp.displace;
    const float3 co = location + moved;
    bp.plane[0] = area_no.x;
    bp.plane[1] = area_no.y;
    bp.plane[2] = area_no.z;
    bp.plane[3] = -(area_no.x * co.x + area_no.y * co.y + area_no.z * co.z);
    result[3] = 1.0f;
    return;
  }
  /* #tilt_apply_to_normal. */
  float3 world = fused_mat3_mul(fp.object_to_world, area_no);
  world = fused_rotate_direction(
      world, float3(fp.axis_1[0], fp.axis_1[1], fp.axis_1[2]), fp.angle_1);
  world = fused_rotate_direction(
      world, float3(fp.axis_2[0], fp.axis_2[1], fp.axis_2[2]), fp.angle_2);
  float length;
  const float3 normal = normalize_cpp(fused_mat3_mul(fp.world_to_object, world), length);
  float3 center = normal * scale;
  center = center * fp.displace;
  center = area_co + center;
  /* The brush's space: its axes, each normalized, scaled by the radius (Clay Strips: the second
   * by the tip's scale too, the third flipped unless the brush is inverted), then inverted (the
   * 3x3 part by its adjugate; the location's part is minus that times the center). */
  const float3 grab = float3(fp.grab_delta[0], fp.grab_delta[1], fp.grab_delta[2]);
  float3 x_axis = cross_v3(normal, grab);
  float3 y_axis = cross_v3(normal, x_axis);
  float3 z_axis = normal;
  if (fp.kind == 1 && fp.flip == 0) {
    z_axis = z_axis * -1.0f;
  }
  x_axis = normalize_cpp(x_axis, length);
  y_axis = normalize_cpp(y_axis, length);
  z_axis = normalize_cpp(z_axis, length);
  const float3 c0 = x_axis * fp.radius;
  float3 c1 = y_axis * fp.radius;
  if (fp.kind == 1) {
    c1 = c1 * fp.tip_scale_x;
  }
  const float3 c2 = z_axis * fp.radius;
  const float3 r0 = cross_v3(c1, c2);
  const float3 r1 = cross_v3(c2, c0);
  const float3 r2 = cross_v3(c0, c1);
  const float det = c0.x * r0.x + c0.y * r0.y + c0.z * r0.z;
  const bool valid = (normal.x != 0.0f || normal.y != 0.0f || normal.z != 0.0f) && det != 0.0f &&
                     isfinite(det);
  if (!valid) {
    /* No plane: the brush pass moves nothing (the caller takes the usual path). */
    for (int k = 0; k < 12; k++) {
      bp.mat[k] = 0.0f;
    }
    bp.offset[0] = 0.0f;
    bp.offset[1] = 0.0f;
    bp.offset[2] = 0.0f;
    result[3] = 0.0f;
    return;
  }
  const float det_inv = precise::divide(1.0f, det);
  const float3 i0 = r0 * det_inv;
  const float3 i1 = r1 * det_inv;
  const float3 i2 = r2 * det_inv;
  /* By column (#set_mat): the inverse's rows are i0, i1, i2. */
  bp.mat[0] = i0.x;
  bp.mat[1] = i1.x;
  bp.mat[2] = i2.x;
  bp.mat[3] = i0.y;
  bp.mat[4] = i1.y;
  bp.mat[5] = i2.y;
  bp.mat[6] = i0.z;
  bp.mat[7] = i1.z;
  bp.mat[8] = i2.z;
  bp.mat[9] = -(i0.x * center.x + i0.y * center.y + i0.z * center.z);
  bp.mat[10] = -(i1.x * center.x + i1.y * center.y + i1.z * center.z);
  bp.mat[11] = -(i2.x * center.x + i2.y * center.y + i2.z * center.z);
  float3 offset;
  if (fp.kind == 1) {
    /* #do_clay_strips_brush. */
    offset = normal * fp.strength;
    offset = offset * fp.radius;
  }
  else {
    /* #mesh_plane_brush (#calc_translations in `plane.cc`). */
    offset = normal * -1.0f;
    offset = offset * fp.radius;
    offset = offset * fp.strength;
  }
  bp.offset[0] = offset.x;
  bp.offset[1] = offset.y;
  bp.offset[2] = offset.z;
  result[3] = 1.0f;
}

/* The neighbor-list buffers every kernel below takes. */
#define NEIGHBOR_BUFFERS \
  device const int *face_offsets [[buffer(9)]], device const int *corner_verts [[buffer(10)]], \
      device const int *vert_face_offsets [[buffer(11)]], device const int *vert_faces [[buffer(12)]], \
      device const uchar *hide_poly [[buffer(13)]]

/* Topology Relax (`relax.cc`, #do_topology_relax_brush_mesh, one of its iterations): the factor at
 * the original position (#calc_topology_relax_factors_faces: the strength before the texture),
 * then the move toward the neighbors' average, projected onto the vertex's plane
 * (#calc_relaxed_translations_faces), into `moves`. Vertices on a mesh boundary are left to the
 * CPU (`p.skip_boundary`: their moves are 0 here). */
kernel void mesh_relax(device const float *positions [[buffer(0)]],
                       device const float *normals [[buffer(1)]],
                       device const float *masks [[buffer(2)]],
                       device const uint4 *tasks [[buffer(3)]],
                       constant Params &p [[buffer(4)]],
                       constant float *lut [[buffer(5)]],
                       device float *moves [[buffer(6)]],
                       device const int *node_verts [[buffer(7)]],
                       device const uchar *hide_vert [[buffer(8)]],
                       NEIGHBOR_BUFFERS,
                       device const float *orig_positions [[buffer(14)]],
                       device const float *orig_normals [[buffer(15)]],
                       device const ulong *boundary_bits [[buffer(16)]],
                       device const float *automask [[buffer(17)]],
                       device const uchar *tex_pixels [[buffer(18)]],
                       uint group [[threadgroup_position_in_grid]],
                       uint local [[thread_position_in_threadgroup]],
                       uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const uint slot = task.w + i;
    float3 translation = float3(0.0f);
    const float3 orig_position = load3(orig_positions, slot);
    float factor = base_factor(p, vert, p.front_face ? load3(orig_normals, slot) : float3(0.0f),
                               masks, hide_vert);
    const float3 delta = location - orig_position;
    float distance = precise::sqrt(delta.x * delta.x + delta.y * delta.y + delta.z * delta.z);
    const float radius = p.radius;
    if (distance >= radius) {
      factor = 0.0f;
    }
    else {
      if (p.hardness != 0.0f) {
        const float threshold = p.hardness * radius;
        if (p.hardness == 1.0f) {
          distance = distance < threshold ? 0.0f : radius;
        }
        else {
          const float radius_inv = 1.0f / radius;
          const float hardness_inv_rcp = 1.0f / (1.0f - p.hardness);
          distance = distance < threshold ?
                         0.0f :
                         (distance * radius_inv - p.hardness) * hardness_inv_rcp * radius;
        }
      }
      factor = (distance >= radius || factor == 0.0f) ?
                   0.0f :
                   factor * curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
      if (p.use_automask != 0) {
        factor *= automask[vert];
      }
    }
    factor *= p.strength;
    if (p.tex.enabled != 0 && factor != 0.0f) {
      factor *= sculpt_texture_value(p.tex, tex_pixels, orig_position);
    }
    const bool boundary = p.skip_boundary != 0 &&
                          ((boundary_bits[vert >> 6] >> ulong(vert & 63u)) & 1ul) != 0;
    if (factor != 0.0f && !boundary) {
      const float3 position = load3(positions, vert);
      int count = 0;
      const float3 smoothed = neighbor_average_counted(vert, float3(0.0f), positions, face_offsets,
                                                       corner_verts, vert_face_offsets, vert_faces,
                                                       hide_poly, p.use_hide_poly, count);
      /* Corner vertices (2 neighbors or fewer) stay. */
      if (count > 2) {
        const float3 n = load3(normals, vert);
        /* #translation_to_plane: #plane_from_point_normal_v3, #closest_to_plane_v3. */
        const float plane_w = -(n.x * position.x + n.y * position.y + n.z * position.z);
        const float len_sq = n.x * n.x + n.y * n.y + n.z * n.z;
        const float side = (smoothed.x * n.x + smoothed.y * n.y + smoothed.z * n.z) + plane_w;
        const float f = precise::divide(-side, len_sq);
        const float3 closest = float3(smoothed.x + n.x * f, smoothed.y + n.y * f,
                                      smoothed.z + n.z * f);
        translation = (closest - position) * factor;
      }
    }
    moves[vert * 3] = translation.x;
    moves[vert * 3 + 1] = translation.y;
    moves[vert * 3 + 2] = translation.z;
  }
}

/* Surface Smooth (`surface_smooth.cc`, #do_surface_smooth_brush_mesh), its factors, computed once
 * per dab from the positions before it, by vertex: the common factor, the strength, clamped. */
kernel void mesh_surface_smooth_factors(device const float *positions [[buffer(0)]],
                                        device const float *normals [[buffer(1)]],
                                        device const float *masks [[buffer(2)]],
                                        device const uint4 *tasks [[buffer(3)]],
                                        constant Params &p [[buffer(4)]],
                                        constant float *lut [[buffer(5)]],
                                        device const int *node_verts [[buffer(7)]],
                                        device const uchar *hide_vert [[buffer(8)]],
                                        device const float *automask [[buffer(17)]],
                                        device const uchar *tex_pixels [[buffer(18)]],
                                        device float *factors [[buffer(21)]],
                                        uint group [[threadgroup_position_in_grid]],
                                        uint local [[thread_position_in_threadgroup]],
                                        uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    float factor = brush_factor(p, load3(positions, vert), vert, normals, masks, hide_vert, lut,
                                automask, tex_pixels);
    factor *= p.strength;
    factors[vert] = clamp(factor, 0.0f, 1.0f);
  }
}

/* Mesh Filter Surface Smooth's factors (#calc_surface_smooth_filter): from hide and mask, times the
 * strength, clamped to 0..1, into `factors` (by vertex). */
kernel void mesh_filter_surface_smooth_factors(device const float *masks [[buffer(2)]],
                                               device const uint4 *tasks [[buffer(3)]],
                                               constant Params &p [[buffer(4)]],
                                               device const int *node_verts [[buffer(7)]],
                                               device const uchar *hide_vert [[buffer(8)]],
                                               device float *factors [[buffer(21)]],
                                               uint group [[threadgroup_position_in_grid]],
                                               uint local [[thread_position_in_threadgroup]],
                                               uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    float factor = hide_mask_factor(p, vert, masks, hide_vert);
    factor *= p.strength;
    /* #clamp_factors (std::clamp). */
    factors[vert] = factor < 0.0f ? 0.0f : (factor > 1.0f ? 1.0f : factor);
  }
}

/* #face_set::vert_has_unique_face_set (all the vertex's faces, hidden ones too). */
static bool vert_unique_face_set(const int vert, constant Params &p,
                                 device const int *vert_face_offsets, device const int *vert_faces,
                                 device const int *face_sets)
{
  if (p.use_face_sets == 0) {
    return true;
  }
  int face_set = -1;
  bool first = true;
  for (int i = vert_face_offsets[vert]; i < vert_face_offsets[vert + 1]; i++) {
    const int fs = face_sets[vert_faces[i]];
    if (first) {
      face_set = fs;
      first = false;
    }
    else if (fs != face_set) {
      return false;
    }
  }
  return true;
}

/* Whether #calc_relaxed_translations_faces keeps `neighbor` (with `filter_boundary_face_sets`, only
 * neighbors without a unique face set). */
static bool relax_keeps(const int neighbor, constant Params &p,
                        device const int *vert_face_offsets, device const int *vert_faces,
                        device const int *face_sets)
{
  return p.relax_filter_face_sets == 0 || p.relax_face_sets == 0 ||
         !vert_unique_face_set(neighbor, p, vert_face_offsets, vert_faces, face_sets);
}

/* Mesh Filter Relax and Relax Face Sets, one step (#calc_relax_filter, #calc_relax_face_sets_filter,
 * vertices not on a mesh boundary: the host leaves steps with any to the CPU): the factor from
 * `factors` (hide, mask, strength, clamped), for Relax Face Sets zeroed by
 * #filter_verts_with_unique_face_sets_mesh; then #calc_relaxed_translations_faces: corner vertices
 * (2 neighbors or fewer) stay, the neighbors kept (Relax Face Sets, filtering: those without a
 * unique face set) averaged, the move to the closest point on the vertex's plane, by the factor;
 * into `moves`. */
kernel void mesh_filter_relax(device const float *positions [[buffer(0)]],
                              device const float *normals [[buffer(1)]],
                              device const uint4 *tasks [[buffer(3)]],
                              constant Params &p [[buffer(4)]],
                              device float *moves [[buffer(6)]],
                              device const int *node_verts [[buffer(7)]],
                              NEIGHBOR_BUFFERS,
                              device const int *face_sets [[buffer(20)]],
                              device const float *factors [[buffer(21)]],
                              uint group [[threadgroup_position_in_grid]],
                              uint local [[thread_position_in_threadgroup]],
                              uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    float factor = factors[vert];
    if (p.relax_filter_face_sets != 0 &&
        (p.relax_face_sets != 0) ==
            vert_unique_face_set(int(vert), p, vert_face_offsets, vert_faces, face_sets))
    {
      factor = 0.0f;
    }
    float3 translation = float3(0.0f);
    if (factor != 0.0f) {
      /* #vert_neighbors_get_mesh's list (#neighbor_average_counted's order). */
      const int first = vert_face_offsets[vert];
      const int last = vert_face_offsets[vert + 1];
      int listed[MAX_LISTED_NEIGHBORS];
      int count = 0;
      bool overflow = false;
      for (int f = first; f < last && !overflow; f++) {
        const int face = vert_faces[f];
        if (p.use_hide_poly && hide_poly[face] != 0) {
          continue;
        }
        const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
        for (int s = 0; s < 2; s++) {
          const int neighbor = s == 0 ? n.x : n.y;
          bool found = false;
          for (int k = count - 1; k >= 0; k--) {
            if (listed[k] == neighbor) {
              found = true;
              break;
            }
          }
          if (found) {
            continue;
          }
          if (count == MAX_LISTED_NEIGHBORS) {
            overflow = true;
            break;
          }
          listed[count++] = neighbor;
        }
      }
      int total = 0, kept = 0;
      float3 smoothed = float3(0.0f);
      if (!overflow) {
        total = count;
        for (int k = 0; k < count; k++) {
          kept += relax_keeps(listed[k], p, vert_face_offsets, vert_faces, face_sets) ? 1 : 0;
        }
        if (total > 2 && kept > 0) {
          const float weight = precise::divide(1.0f, float(kept));
          for (int k = 0; k < count; k++) {
            if (relax_keeps(listed[k], p, vert_face_offsets, vert_faces, face_sets)) {
              smoothed += load3(positions, uint(listed[k])) * weight;
            }
          }
        }
      }
      else {
        /* Many neighbors: walk the faces again (no list), in the same order. */
        for (int pass = 0; pass < 2; pass++) {
          const float weight = pass == 1 ? precise::divide(1.0f, float(kept)) : 0.0f;
          for (int f = first; f < last; f++) {
            const int face = vert_faces[f];
            if (p.use_hide_poly && hide_poly[face] != 0) {
              continue;
            }
            const int2 n = adjacent_verts(face, int(vert), face_offsets, corner_verts);
            for (int s = 0; s < 2; s++) {
              const int neighbor = s == 0 ? n.x : n.y;
              if ((s == 1 && n.y == n.x) ||
                  neighbor_seen(neighbor, int(vert), first, f, face_offsets, corner_verts,
                                vert_faces, hide_poly, p.use_hide_poly))
              {
                continue;
              }
              const bool keep = relax_keeps(neighbor, p, vert_face_offsets, vert_faces, face_sets);
              if (pass == 0) {
                total++;
                kept += keep ? 1 : 0;
              }
              else if (keep) {
                smoothed += load3(positions, uint(neighbor)) * weight;
              }
            }
          }
          if (pass == 0 && !(total > 2 && kept > 0)) {
            break;
          }
        }
      }
      if (total > 2 && kept > 0) {
        const float3 position = load3(positions, vert);
        const float3 n = load3(normals, vert);
        /* #translation_to_plane: #plane_from_point_normal_v3, #closest_to_plane_v3. */
        const float plane_w = -(n.x * position.x + n.y * position.y + n.z * position.z);
        const float len_sq = n.x * n.x + n.y * n.y + n.z * n.z;
        const float side = (smoothed.x * n.x + smoothed.y * n.y + smoothed.z * n.z) + plane_w;
        const float f = precise::divide(-side, len_sq);
        const float3 closest = float3(smoothed.x + n.x * f, smoothed.y + n.y * f,
                                      smoothed.z + n.z * f);
        translation = (closest - position) * factor;
      }
    }
    moves[vert * 3] = translation.x;
    moves[vert * 3 + 1] = translation.y;
    moves[vert * 3 + 2] = translation.z;
  }
}

/* Surface Smooth, an iteration's first step (#smooth::surface_smooth_laplacian_step): the
 * vertex's Laplacian displacement (into the stroke's array, by vertex) and its move to the
 * neighbors' average (into `moves`), by its factor. */
kernel void mesh_surface_smooth_laplacian(device const float *positions [[buffer(0)]],
                                          device const uint4 *tasks [[buffer(3)]],
                                          constant Params &p [[buffer(4)]],
                                          device float *moves [[buffer(6)]],
                                          device const int *node_verts [[buffer(7)]],
                                          NEIGHBOR_BUFFERS,
                                          device const float *orig_positions [[buffer(14)]],
                                          device float *laplacian [[buffer(19)]],
                                          device const float *factors [[buffer(21)]],
                                          uint group [[threadgroup_position_in_grid]],
                                          uint local [[thread_position_in_threadgroup]],
                                          uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const uint slot = task.w + i;
    const float3 position = load3(positions, vert);
    int count = 0;
    /* #neighbor_data_average_mesh: 0 without neighbors (#mix_indices); the filter's
     * #neighbor_data_average_mesh_check_loose: the position. */
    const float3 average = neighbor_average_counted(vert, p.ss_check_loose != 0 ? position :
                                                                                float3(0.0f),
                                                    positions, face_offsets,
                                                    corner_verts, vert_face_offsets, vert_faces,
                                                    hide_poly, p.use_hide_poly, count);
    const float3 weighted_o = load3(orig_positions, slot) * p.ss_alpha;
    const float3 weighted_q = position * (1.0f - p.ss_alpha);
    const float3 d = weighted_o + weighted_q;
    const float3 disp = average - d;
    laplacian[vert * 3] = disp.x;
    laplacian[vert * 3 + 1] = disp.y;
    laplacian[vert * 3 + 2] = disp.z;
    const float3 translation = (average - position) * factors[vert];
    moves[vert * 3] = translation.x;
    moves[vert * 3 + 1] = translation.y;
    moves[vert * 3 + 2] = translation.z;
  }
}

/* Surface Smooth, an iteration's second step (#smooth::surface_smooth_displace_step): the move
 * against the blend of the vertex's and its neighbors' Laplacian displacements, by its factor. */
kernel void mesh_surface_smooth_displace(device const uint4 *tasks [[buffer(3)]],
                                         constant Params &p [[buffer(4)]],
                                         device float *moves [[buffer(6)]],
                                         device const int *node_verts [[buffer(7)]],
                                         NEIGHBOR_BUFFERS,
                                         device const float *laplacian [[buffer(19)]],
                                         device const float *factors [[buffer(21)]],
                                         uint group [[threadgroup_position_in_grid]],
                                         uint local [[thread_position_in_threadgroup]],
                                         uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    int count = 0;
    const float3 average = neighbor_average_counted(vert, p.ss_check_loose != 0 ?
                                                              load3(laplacian, vert) :
                                                              float3(0.0f),
                                                    laplacian, face_offsets,
                                                    corner_verts, vert_face_offsets, vert_faces,
                                                    hide_poly, p.use_hide_poly, count);
    float3 b_current_vert = average * (1.0f - p.ss_beta);
    b_current_vert += load3(laplacian, vert) * p.ss_beta;
    const float3 translation = -b_current_vert * factors[vert];
    moves[vert * 3] = translation.x;
    moves[vert * 3 + 1] = translation.y;
    moves[vert * 3 + 2] = translation.z;
  }
}
/* Queued dabs: the current positions of a newly touched node's shared vertices (in queue order,
 * before the dab's brush kernels), for its undo copy. */
kernel void mesh_gather(device const float *positions [[buffer(0)]],
                        device const int *verts [[buffer(1)]],
                        device float *out [[buffer(2)]],
                        constant uint &count [[buffer(3)]],
                        uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint vert = uint(verts[i]);
  out[i * 3] = positions[vert * 3];
  out[i * 3 + 1] = positions[vert * 3 + 1];
  out[i * 3 + 2] = positions[vert * 3 + 2];
}
)MSL";

struct Shared {
  std::mutex mutex;
  bool tried = false;
  bool ok = false;
  /** -=S=- (12-09): the kernels are compiled and taken up (#kernels_take_up); until then every
   * call declines. `stroke_begun`: a stroke or a filter has begun in this run of the app. */
  bool usable = false;
  bool stroke_begun = false;
  id<MTLDevice> device = nil;
  id<MTLCommandQueue> queue = nil;
  id<MTLComputePipelineState> offset_pipeline = nil;
  id<MTLComputePipelineState> smooth_pipeline = nil;
  id<MTLComputePipelineState> apply_pipeline = nil;
  id<MTLComputePipelineState> bounds_pipeline = nil;
  id<MTLComputePipelineState> face_normals_pipeline = nil;
  id<MTLComputePipelineState> vert_normals_pipeline = nil;
  id<MTLComputePipelineState> clay_strips_pipeline = nil;
  id<MTLComputePipelineState> plane_pipeline = nil;
  id<MTLComputePipelineState> orig_offset_pipeline = nil;
  /** Pose (`mesh_pose`, after #POSE_GPU_MSL); nil: Pose stays on the CPU, the rest unaffected. */
  id<MTLComputePipelineState> pose_pipeline = nil;
  id<MTLComputePipelineState> area_pipeline = nil;
  id<MTLComputePipelineState> crease_pipeline = nil;
  id<MTLComputePipelineState> layer_pipeline = nil;
  id<MTLComputePipelineState> snake_hook_pipeline = nil;
  id<MTLComputePipelineState> slide_pipeline = nil;
  id<MTLComputePipelineState> restore_pipeline = nil;
  id<MTLComputePipelineState> multiplane_pipeline = nil;
  id<MTLComputePipelineState> mask_pipeline = nil;
  id<MTLComputePipelineState> mask_flags_pipeline = nil;
  id<MTLComputePipelineState> filter_pipeline = nil;
  id<MTLComputePipelineState> filter_smooth_pipeline = nil;
  /** Smooth Mask (not required: without them the brush stays on the CPU). */
  id<MTLComputePipelineState> smooth_mask_average_pipeline = nil;
  id<MTLComputePipelineState> smooth_mask_apply_pipeline = nil;
  /** Mesh Filter Relax / Relax Face Sets (not required: without it they stay on the CPU). */
  id<MTLComputePipelineState> filter_relax_pipeline = nil;
  /** Draw Face Sets (not required: without it the brush stays on the CPU). */
  id<MTLComputePipelineState> face_set_pipeline = nil;
  /** Mesh Filter Surface Smooth's factors (not required: without it the filter stays on the CPU). */
  id<MTLComputePipelineState> filter_surface_smooth_factors_pipeline = nil;
  /** Mesh Filter Sharpen (not required: without it the filter stays on the CPU). */
  id<MTLComputePipelineState> filter_sharpen_pipeline = nil;
  id<MTLComputePipelineState> relax_pipeline = nil;
  id<MTLComputePipelineState> surface_smooth_factors_pipeline = nil;
  id<MTLComputePipelineState> surface_smooth_laplacian_pipeline = nil;
  id<MTLComputePipelineState> surface_smooth_displace_pipeline = nil;
  id<MTLComputePipelineState> gather_pipeline = nil;
  id<MTLComputePipelineState> fused_plane_pipeline = nil;
  /** The arrays wrapped so far (a new buffer around an array costs a GPU mapping of its pages on
   * its first use, about 12 us per MB), with the VM objects behind their first and last page: an
   * array freed and made again at the same address has new ones, and must not reuse the old
   * mapping (#wrap). */
  struct CachedWrap {
    uintptr_t start;
    uintptr_t length;
    uint64_t object_first;
    uint64_t object_last;
    id<MTLBuffer> buffer;
  };
  Vector<CachedWrap> wraps;
  const void *wraps_stroke = nullptr;
  /** Development log (`gpu_dense_log_`): bytes wrapped anew since the last GPU call. */
  uint64_t new_wrap_bytes = 0;
  /** Development log: when the current call started (its CPU preparation ends at the commit). */
  double call_start = 0.0;
  /** Small per-call buffers (task lists, bounds, sums), kept and grown: making new ones costs
   * tens of microseconds a call. Calls hold the mutex and wait for the GPU, so one set serves. */
  id<MTLBuffer> pool[9] = {nil, nil, nil, nil, nil, nil, nil, nil, nil};
  /** Deferred completion (#mesh_set_deferred): the last brush dab's GPU work, committed, and what
   * is left to do when it is done (#finish_dab). */
  bool deferred = false;
  /** A filter's iterations in one go (#mesh_filter_batch): each one's GPU work is committed behind
   * the last without waiting; the batch's end waits once. */
  bool filter_batch = false;
  /** The filter (its cache) whose iteration #pending is, or null. */
  const void *pending_filter = nullptr;
  struct Pending {
    id<MTLCommandBuffer> command_buffer = nil;
    bool mask = false;
    bke::pbvh::Tree *pbvh = nullptr;
    /** For the damage (SHARiT F3) when its bounds land. */
    const Object *object = nullptr;
    Vector<int> task_nodes;
    id<MTLBuffer> results = nil;
  } pending;
  /**
   * Queued dabs (#mesh_queue_drain), oldest first. Each holds its command buffer, the nodes it
   * moved and their bounds (written by the GPU), its own task and bounds buffers (the pool's are
   * reused by the next call), and the undo fix-ups: the shared vertices of the nodes it was the
   * first to touch, gathered on the GPU before its brush kernels, copied into those nodes' undo
   * positions when it lands.
   */
  struct QueuedDab {
    id<MTLCommandBuffer> command_buffer = nil;
    uint64_t seq = 0;
    Vector<int> task_nodes;
    id<MTLBuffer> tasks = nil;
    id<MTLBuffer> results = nil;
    id<MTLBuffer> fix_verts = nil;
    id<MTLBuffer> fix_out = nil;
    /** Undo positions to write (`count` values each), in #fix_out's order. */
    Vector<std::pair<float3 *, int64_t>> fix_targets;
    /** Development log: when it was committed. */
    double commit_time = 0.0;
  };
  Vector<QueuedDab> queued;
  /** Nodes landed whose parents' bounds aren't made yet (#queue_drain_all). */
  Vector<int> unflushed;
  /** A stroke started since the queue last looked (#mesh_stroke_begin): nothing is touched yet. */
  bool queue_new_stroke = true;
  bke::pbvh::Tree *queue_pbvh = nullptr;
  const Object *queue_object = nullptr;
  /** The mesh positions the queued dabs write. */
  const float3 *queue_positions = nullptr;
  int64_t queue_positions_num = 0;
  /** Sequence numbers: the last queued dab, and the last one landed (every one up to it is done
   * and complete on the CPU). */
  uint64_t queue_seq = 0;
  uint64_t landed_seq = 0;
  /** #landed_seq when the last brush call into the module ended: a dab's undo push happens after
   * that, so only dabs after it can have been unfinished when it read the positions. */
  uint64_t landed_at_call = 0;
  /** Per node: the last queued dab that moved its own vertices (0: none), the dab whose undo
   * fix-up it waits for (0: none), and whether the stroke has touched it (its undo copy made). */
  Array<uint64_t> node_written;
  Array<uint64_t> node_fix;
  BitVector<> node_seen;
  const void *queue_tree = nullptr;
  /** Per vertex: the node that owns it (made when first needed, per tree). */
  Array<int> vert_owner;
  const void *owner_tree = nullptr;
  /** Spare shared buffers for queued dabs (returned when they land). */
  Vector<id<MTLBuffer>> spare;
  /** Development (`gpu_dense_log_`): dabs queued, drains, waits at the queue's depth limit, and
   * ray waits, per stroke. */
  /** Fused plane dabs: done, without a plane, with nodes outside the expected ones. */
  int64_t fused_stats[3] = {0, 0, 0};
  /** The stroke whose dabs were far too small to fuse, at this radius (#mesh_plane_fused_wanted). */
  const void *fused_small_cache = nullptr;
  float fused_small_radius = 0.0f;
  int64_t queue_stats[4] = {0, 0, 0, 0};
  /** Smooth's moves, by vertex. */
  id<MTLBuffer> scratch = nil;
  /** Surface Smooth: the dab's factors, by vertex (GPU only). */
  id<MTLBuffer> factors = nil;

  /** The BVH tree's leaf vertex lists (#MeshNode::all_verts, own vertices first), one after
   * another, and per node where its list starts (nodes + 1 values), how many are its own, and the
   * list's address (to notice a rebuilt node). */
  const void *tree = nullptr;
  id<MTLBuffer> node_verts = nil;
  Array<int64_t> node_first;
  Array<int> node_unique;
  Array<const int *> node_data;
  /** Per node: whether any of its own vertices is on a mesh boundary (-1: not looked yet). */
  Array<int8_t> node_boundary;
  /** Where each node's own vertices start when packed one node after another (nodes + 1 values):
   * the node's slot in the original arrays below. */
  Array<int64_t> node_unique_first;
  /** The stroke's original positions and normals (the undo copies, #orig_position_data_lookup_mesh)
   * at the nodes' slots, copied when a node first needs them in a stroke; and per node the undo
   * copy they came from (nullptr: not copied). */
  id<MTLBuffer> orig_positions = nil;
  id<MTLBuffer> orig_normals = nil;
  Array<const float3 *> orig_source;
  /** The leaf faces (#MeshNode::faces), the same way, for the normals. */
  const void *faces_tree = nullptr;
  id<MTLBuffer> node_faces = nil;
  Array<int64_t> node_faces_first;
  Array<const int *> node_faces_data;
};

Shared &shared()
{
  static Shared shared;
  return shared;
}

/** The module's whole kernel source. */
NSString *kernels_source()
{
  return [[[@(texture_msl) stringByAppendingString:@(kernel_source)]
      stringByAppendingString:@(POSE_GPU_MSL)] stringByAppendingString:@(pose_kernel_source)];
}

/** The kernels, compiled ahead on their own thread (`sculpt_gpu_warm.hh`). */
KernelWarmUp &warm_up()
{
  static KernelWarmUp warm;
  return warm;
}

void kernels_ready_on_main();

/** Begins the kernels' compile, if nothing began it. */
void kernels_compile_begin()
{
  warm_up().start(kernels_source, "mesh", kernels_ready_on_main);
}

/**
 * Takes the kernels up if their compile is over (and begins it if nobody did): from here on
 * #shared_ensure sets the module up with them. Called with the mutex held, and only where no
 * stroke or filter is running: the CPU and the GPU never share a stroke.
 */
void kernels_take_up(Shared &s)
{
  if (s.usable) {
    return;
  }
  if (warm_up().ready()) {
    s.usable = true;
  }
  else {
    kernels_compile_begin();
  }
}

/** The compile is over, on the main thread between Blender's steps: the kernels are taken up
 * here if no stroke or filter has begun yet (one that has may still be running: then the next
 * one's begin takes them up). */
void kernels_ready_on_main()
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  if (!s.stroke_begun) {
    kernels_take_up(s);
  }
}

/** Called with the mutex held. False until the kernels are taken up (#kernels_take_up): the
 * caller declines and the CPU does the work. Compiles nothing: the pipelines are the warm-up's. */
bool shared_ensure(Shared &s)
{
  if (s.tried) {
    return s.ok;
  }
  if (!s.usable) {
    return false;
  }
  s.tried = true;
  const KernelWarmUp &warm = warm_up();
  s.device = warm.device();
  if (s.device == nil) {
    return false;
  }
  s.queue = [s.device newCommandQueue];
  auto pipeline = [&](NSString *name) -> id<MTLComputePipelineState> {
    /* (A kernel that is missing or did not compile was logged by the warm-up.) */
    return warm.pipeline(name);
  };
  s.offset_pipeline = pipeline(@"mesh_offset");
  s.smooth_pipeline = pipeline(@"mesh_smooth");
  s.apply_pipeline = pipeline(@"mesh_apply_moves");
  s.bounds_pipeline = pipeline(@"mesh_node_bounds");
  s.face_normals_pipeline = pipeline(@"mesh_face_normals");
  s.vert_normals_pipeline = pipeline(@"mesh_vert_normals");
  s.clay_strips_pipeline = pipeline(@"mesh_clay_strips");
  s.plane_pipeline = pipeline(@"mesh_plane");
  s.orig_offset_pipeline = pipeline(@"mesh_orig_offset");
  s.pose_pipeline = pipeline(@"mesh_pose");
  s.area_pipeline = pipeline(@"mesh_area");
  s.crease_pipeline = pipeline(@"mesh_crease");
  s.layer_pipeline = pipeline(@"mesh_layer");
  s.snake_hook_pipeline = pipeline(@"mesh_snake_hook");
  s.slide_pipeline = pipeline(@"mesh_slide");
  s.restore_pipeline = pipeline(@"mesh_restore");
  s.multiplane_pipeline = pipeline(@"mesh_multiplane");
  s.mask_pipeline = pipeline(@"mesh_mask");
  s.mask_flags_pipeline = pipeline(@"mesh_mask_flags");
  s.filter_pipeline = pipeline(@"mesh_filter");
  s.filter_smooth_pipeline = pipeline(@"mesh_filter_smooth");
  s.filter_sharpen_pipeline = pipeline(@"mesh_filter_sharpen");
  s.filter_surface_smooth_factors_pipeline = pipeline(@"mesh_filter_surface_smooth_factors");
  s.face_set_pipeline = pipeline(@"mesh_face_set");
  s.filter_relax_pipeline = pipeline(@"mesh_filter_relax");
  s.smooth_mask_average_pipeline = pipeline(@"mesh_smooth_mask_average");
  s.smooth_mask_apply_pipeline = pipeline(@"mesh_smooth_mask_apply");
  s.relax_pipeline = pipeline(@"mesh_relax");
  s.surface_smooth_factors_pipeline = pipeline(@"mesh_surface_smooth_factors");
  s.surface_smooth_laplacian_pipeline = pipeline(@"mesh_surface_smooth_laplacian");
  s.surface_smooth_displace_pipeline = pipeline(@"mesh_surface_smooth_displace");
  s.gather_pipeline = pipeline(@"mesh_gather");
  s.fused_plane_pipeline = pipeline(@"mesh_fused_plane");
  s.ok = s.fused_plane_pipeline && s.gather_pipeline && s.relax_pipeline && s.surface_smooth_factors_pipeline &&
         s.surface_smooth_laplacian_pipeline && s.surface_smooth_displace_pipeline &&
         s.filter_pipeline && s.filter_smooth_pipeline && s.mask_pipeline && s.mask_flags_pipeline && s.multiplane_pipeline && s.restore_pipeline && s.slide_pipeline && s.crease_pipeline && s.layer_pipeline && s.snake_hook_pipeline && s.offset_pipeline && s.smooth_pipeline && s.apply_pipeline && s.bounds_pipeline &&
         s.face_normals_pipeline && s.vert_normals_pipeline && s.clay_strips_pipeline &&
         s.plane_pipeline && s.orig_offset_pipeline && s.area_pipeline;
  return s.ok;
}

/** Threads for a node's threadgroup on this pipeline: a whole number of SIMD groups. */
NSUInteger group_threads(id<MTLComputePipelineState> pipeline)
{
  const NSUInteger width = std::max<NSUInteger>(pipeline.threadExecutionWidth, 1);
  const NSUInteger most = std::min<NSUInteger>(GROUP_THREADS,
                                               pipeline.maxTotalThreadsPerThreadgroup);
  return std::max<NSUInteger>(most / width * width, width);
}

/** The VM object behind the address (its id), 0 when unknown. */
uint64_t region_object(const uintptr_t address)
{
  vm_address_t region = vm_address_t(address);
  vm_size_t size = 0;
  vm_region_top_info_data_t info;
  mach_msg_type_number_t count = VM_REGION_TOP_INFO_COUNT;
  mach_port_t object_name = MACH_PORT_NULL;
  if (vm_region_64(mach_task_self(),
                   &region,
                   &size,
                   VM_REGION_TOP_INFO,
                   reinterpret_cast<vm_region_info_t>(&info),
                   &count,
                   &object_name) != KERN_SUCCESS)
  {
    return 0;
  }
  if (region > address || address >= region + size) {
    return 0;
  }
  /* The id alone can repeat across regions: with the region's start it names the mapping. */
  return (uint64_t(info.obj_id) << 32) ^ uint64_t(region);
}

/** The array as a Metal buffer without a copy, and its offset in it; nil when Metal refuses. Kept
 * while the same memory stays behind the address (#region_object). */
id<MTLBuffer> wrap(Shared &s, const void *data, const size_t size, size_t &r_offset)
{
  if (data == nullptr || size == 0) {
    return nil;
  }
  const uintptr_t page = vm_page_size;
  const uintptr_t start = uintptr_t(data) & ~(page - 1);
  const uintptr_t end = (uintptr_t(data) + size + page - 1) & ~(page - 1);
  r_offset = uintptr_t(data) - start;
  const uint64_t object_first = region_object(start);
  const uint64_t object_last = region_object(end - 1);
  for (const int64_t i : s.wraps.index_range()) {
    const Shared::CachedWrap &cached = s.wraps[i];
    if (cached.start == start && cached.length == end - start) {
      if (object_first != 0 && cached.object_first == object_first &&
          cached.object_last == object_last)
      {
        return cached.buffer;
      }
      /* The memory behind the address changed: a new mapping. */
      s.wraps.remove(i);
      break;
    }
  }
  bke::sculpt_timing::Scope wrap_timing(bke::sculpt_timing::NormalsStitch);
  id<MTLBuffer> buffer = [s.device newBufferWithBytesNoCopy:reinterpret_cast<void *>(start)
                                                     length:end - start
                                                    options:MTLResourceStorageModeShared
                                                deallocator:nil];
  if (buffer != nil) {
    s.new_wrap_bytes += end - start;
    if (s.wraps.size() >= 32) {
      s.wraps.remove(0);
    }
    s.wraps.append({start, end - start, object_first, object_last, buffer});
  }
  return buffer;
}

template<typename T> id<MTLBuffer> wrap(Shared &s, const Span<T> span, size_t &r_offset)
{
  return wrap(s, span.data(), span.size_in_bytes(), r_offset);
}

/** Called with the mutex held: the tree's vertex lists, made again when the tree or a node of the
 * dab changed. */
bool ensure_node_verts(Shared &s,
                       const Span<bke::pbvh::MeshNode> nodes,
                       const IndexMask &node_mask)
{
  bool valid = s.tree == nodes.data() && s.node_verts != nil &&
               s.node_unique.size() == nodes.size();
  if (valid) {
    node_mask.foreach_index([&](const int i) {
      const Span<int> all = nodes[i].all_verts();
      if (all.data() != s.node_data[i] || all.size() != s.node_first[i + 1] - s.node_first[i] ||
          nodes[i].verts().size() != s.node_unique[i])
      {
        valid = false;
      }
    });
  }
  if (valid) {
    return true;
  }
  const int64_t nodes_num = nodes.size();
  s.tree = nullptr;
  s.node_verts = nil;
  s.node_first.reinitialize(nodes_num + 1);
  s.node_unique.reinitialize(nodes_num);
  s.node_data.reinitialize(nodes_num);
  s.node_boundary.reinitialize(nodes_num);
  s.node_boundary.fill(-1);
  s.node_unique_first.reinitialize(nodes_num + 1);
  s.orig_source.reinitialize(nodes_num);
  s.orig_source.fill(nullptr);
  s.orig_positions = nil;
  s.orig_normals = nil;
  s.node_first[0] = 0;
  s.node_unique_first[0] = 0;
  for (const int64_t i : IndexRange(nodes_num)) {
    const Span<int> all = nodes[i].all_verts();
    s.node_first[i + 1] = s.node_first[i] + all.size();
    s.node_unique[i] = int(nodes[i].verts().size());
    s.node_unique_first[i + 1] = s.node_unique_first[i] + s.node_unique[i];
    s.node_data[i] = all.data();
  }
  const int64_t total = s.node_first[nodes_num];
  if (total > int64_t(UINT32_MAX)) {
    return false;
  }
  id<MTLBuffer> buffer = [s.device newBufferWithLength:std::max<int64_t>(total, 1) * sizeof(int)
                                               options:MTLResourceStorageModeShared];
  if (buffer == nil) {
    return false;
  }
  int *dst = static_cast<int *>(buffer.contents);
  /* Isolated: the mutex is held, so this thread must not pick up other work meanwhile. */
  threading::isolate_task([&] {
    threading::parallel_for(IndexRange(nodes_num), 64, [&](const IndexRange range) {
      for (const int64_t i : range) {
        const Span<int> all = nodes[i].all_verts();
        std::copy(all.begin(), all.end(), dst + s.node_first[i]);
      }
    });
  });
  s.node_verts = buffer;
  s.tree = nodes.data();
  return true;
}

/** Called with the mutex held: the tree's face lists (#ensure_node_verts for faces). */
bool ensure_node_faces(Shared &s,
                       const Span<bke::pbvh::MeshNode> nodes,
                       const IndexMask &node_mask)
{
  bool valid = s.faces_tree == nodes.data() && s.node_faces != nil &&
               s.node_faces_data.size() == nodes.size();
  if (valid) {
    node_mask.foreach_index([&](const int i) {
      const Span<int> faces = nodes[i].faces();
      if (faces.data() != s.node_faces_data[i] ||
          faces.size() != s.node_faces_first[i + 1] - s.node_faces_first[i])
      {
        valid = false;
      }
    });
  }
  if (valid) {
    return true;
  }
  const int64_t nodes_num = nodes.size();
  s.faces_tree = nullptr;
  s.node_faces = nil;
  s.node_faces_first.reinitialize(nodes_num + 1);
  s.node_faces_data.reinitialize(nodes_num);
  s.node_faces_first[0] = 0;
  for (const int64_t i : IndexRange(nodes_num)) {
    const Span<int> faces = nodes[i].faces();
    s.node_faces_first[i + 1] = s.node_faces_first[i] + faces.size();
    s.node_faces_data[i] = faces.data();
  }
  const int64_t total = s.node_faces_first[nodes_num];
  if (total > int64_t(UINT32_MAX)) {
    return false;
  }
  id<MTLBuffer> buffer = [s.device newBufferWithLength:std::max<int64_t>(total, 1) * sizeof(int)
                                               options:MTLResourceStorageModeShared];
  if (buffer == nil) {
    return false;
  }
  int *dst = static_cast<int *>(buffer.contents);
  /* Isolated: the mutex is held, so this thread must not pick up other work meanwhile. */
  threading::isolate_task([&] {
    threading::parallel_for(IndexRange(nodes_num), 64, [&](const IndexRange range) {
      for (const int64_t i : range) {
        const Span<int> faces = nodes[i].faces();
        std::copy(faces.begin(), faces.end(), dst + s.node_faces_first[i]);
      }
    });
  });
  s.node_faces = buffer;
  s.faces_tree = nodes.data();
  return true;
}

/**
 * Called with the mutex held: the original positions and normals of the nodes (in the original
 * arrays at their slots), copied from the undo step when not there yet. `r_has_orig` says per node
 * whether it has an undo copy. False when Metal fails or a copy doesn't fit its node.
 */
bool ensure_orig(Shared &s,
                 const Object &object,
                 const Span<bke::pbvh::MeshNode> nodes,
                 const Span<int> node_indices,
                 MutableSpan<bool> r_has_orig)
{
  const int64_t slots = s.node_unique_first.last();
  if (s.orig_positions == nil || s.orig_normals == nil) {
    s.orig_positions = [s.device newBufferWithLength:std::max<int64_t>(slots, 1) * sizeof(float3)
                                             options:MTLResourceStorageModeShared];
    s.orig_normals = [s.device newBufferWithLength:std::max<int64_t>(slots, 1) * sizeof(float3)
                                           options:MTLResourceStorageModeShared];
    s.orig_source.fill(nullptr);
    if (s.orig_positions == nil || s.orig_normals == nil) {
      s.orig_positions = nil;
      s.orig_normals = nil;
      return false;
    }
  }
  float3 *dst_positions = static_cast<float3 *>(s.orig_positions.contents);
  float3 *dst_normals = static_cast<float3 *>(s.orig_normals.contents);
  std::atomic<bool> fits = true;
  /* Isolated: the mutex is held, so this thread must not pick up other work meanwhile. */
  threading::isolate_task([&] {
    threading::parallel_for(node_indices.index_range(), 16, [&](const IndexRange range) {
      for (const int64_t k : range) {
        const int i = node_indices[k];
        const std::optional<OrigPositionData> data = orig_position_data_lookup_mesh(object,
                                                                                    nodes[i]);
        r_has_orig[k] = data.has_value();
        if (!data) {
          continue;
        }
        if (data->positions.size() != s.node_unique[i] ||
            data->normals.size() != data->positions.size())
        {
          fits = false;
          continue;
        }
        if (s.orig_source[i] == data->positions.data()) {
          continue;
        }
        const int64_t slot = s.node_unique_first[i];
        std::copy(data->positions.begin(), data->positions.end(), dst_positions + slot);
        std::copy(data->normals.begin(), data->normals.end(), dst_normals + slot);
        s.orig_source[i] = data->positions.data();
      }
    });
  });
  return fits;
}

/**
 * Called with the mutex held at the start of each GPU call in a stroke. A new stroke reads the
 * development switches, lets go of wrapped arrays that are gone, and forgets the last stroke's
 * undo copies (new ones may sit where the last stroke's were).
 */
bool begin_owner(Shared &s, const void *owner, const bool first_step)
{
  if (s.wraps_stroke != owner || first_step) {
    read_switches();
    s.wraps_stroke = owner;
    /* Let go of the mappings of arrays that are gone (a deleted or remeshed mesh, say), so their
     * memory isn't held. */
    s.wraps.remove_if([](const Shared::CachedWrap &cached) {
      return region_object(cached.start) != cached.object_first ||
             region_object(cached.start + cached.length - 1) != cached.object_last;
    });
    if (!s.orig_source.is_empty()) {
      s.orig_source.fill(nullptr);
    }
  }
  return true;
}

/** #begin_owner for a stroke. */
bool begin_call(Shared &s, const StrokeCache &cache)
{
  return begin_owner(s, &cache, stroke_is_first_brush_step(cache));
}

void wait_pending(Shared &s);
void queue_drain_all(Shared &s);

/** #begin_call at the very start of an entry point, before anything can decline the call: a
 * stroke's first step always reaches it. `keep_queue`: queued dabs stay queued (the caller
 * decides; a brush dab that may itself be queued). */
void note_stroke(const StrokeCache &cache, const bool keep_queue = false)
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  /* Any deferred dab is finished first: what follows reads the positions and the bounds. */
  wait_pending(s);
  if (!keep_queue) {
    queue_drain_all(s);
  }
  s.call_start = CACurrentMediaTime();
  begin_call(s, cache);
}

/**
 * Smooth's moves of mesh-boundary vertices, from the current positions, as #do_smooth_brush_mesh
 * computes them (the factor without clipping, which the GPU path never takes).
 */
void boundary_smooth_moves(const SculptSession &ss,
                           const Brush &brush,
                           const Span<float3> positions,
                           const Span<float3> normals,
                           const MeshAttributeData &attribute_data,
                           const OffsetIndices<int> faces,
                           const Span<int> corner_verts,
                           const GroupedSpan<int> vert_to_face,
                           const SculptBoundaryInfoCache &boundary,
                           const Span<int> verts,
                           const float strength,
                           const Span<float> automask,
                           MutableSpan<float3> r_moves)
{
  const StrokeCache &cache = *ss.cache;
  Array<float> factors(verts.size());
  Array<float> distances(verts.size());
  fill_factor_from_hide_and_mask(attribute_data.hide_vert, attribute_data.mask, verts, factors);
  if (brush.flag & BRUSH_FRONTFACE) {
    calc_front_face(cache.view_normal_symm, normals, verts, factors);
  }
  calc_brush_distances(ss, positions, verts, eBrushFalloffShape(brush.falloff_shape), distances);
  filter_distances_with_radius(cache.radius, distances, factors);
  apply_hardness_to_distances(cache, distances);
  calc_brush_strength_factors(cache, brush, distances, factors);
  if (!automask.is_empty()) {
    /* #auto_mask::calc_vert_factors's values for these vertices (#dab_automask). */
    for (const int64_t i : verts.index_range()) {
      factors[i] *= automask[verts[i]];
    }
  }
  calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, positions, verts, factors);
  scale_factors(factors, strength);
  Vector<int> neighbor_offsets;
  Vector<int> neighbor_data;
  const GroupedSpan<int> neighbors = calc_vert_neighbors_interior(faces,
                                                                  corner_verts,
                                                                  vert_to_face,
                                                                  boundary.verts,
                                                                  boundary.edges,
                                                                  attribute_data.hide_poly,
                                                                  verts,
                                                                  factors,
                                                                  neighbor_offsets,
                                                                  neighbor_data);
  Array<float3> new_positions(verts.size());
  smooth::neighbor_data_average_mesh_check_loose<float3>(
      positions, verts, neighbors, new_positions.as_mutable_span());
  translations_from_new_positions(new_positions, verts, positions, r_moves);
  scale_translations(r_moves, factors);
}

/**
 * Topology Relax: the factors (#calc_topology_relax_factors_faces) of the mesh-boundary vertices
 * of the dab's nodes, in the order the dab collects them (nodes with boundary vertices in task
 * order, their vertices in node order).
 */
Array<float> boundary_relax_factors(const Depsgraph & /*depsgraph*/,
                                    const Object &object,
                                    const Brush &brush,
                                    const MeshAttributeData &attribute_data,
                                    const Span<bke::pbvh::MeshNode> nodes,
                                    const Span<int> task_nodes,
                                    const Span<int8_t> node_boundary,
                                    const float strength,
                                    const Span<float> automask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;
  const BitVector<> &boundary = ss.boundary_info_cache->verts;
  Vector<float> result;
  for (const int i : task_nodes) {
    if (node_boundary[i] != 1) {
      continue;
    }
    const Span<int> verts = nodes[i].verts();
    const OrigPositionData orig_data = orig_position_data_get_mesh(object, nodes[i]);
    Array<float> factors(verts.size());
    Array<float> distances(verts.size());
    fill_factor_from_hide_and_mask(attribute_data.hide_vert, attribute_data.mask, verts, factors);
    if (brush.flag & BRUSH_FRONTFACE) {
      calc_front_face(cache.view_normal_symm, orig_data.normals, factors);
    }
    calc_brush_distances(
        ss, orig_data.positions, eBrushFalloffShape(brush.falloff_shape), distances);
    filter_distances_with_radius(cache.radius, distances, factors);
    apply_hardness_to_distances(cache, distances);
    calc_brush_strength_factors(cache, brush, distances, factors);
    if (!automask.is_empty()) {
      for (const int64_t k : verts.index_range()) {
        factors[k] *= automask[verts[k]];
      }
    }
    scale_factors(factors, strength);
    calc_brush_texture_factors(PaintMode::Sculpt, ss, brush, orig_data.positions, factors);
    for (const int64_t k : verts.index_range()) {
      if (boundary[verts[k]]) {
        result.append(factors[k]);
      }
    }
  }
  return result.as_span();
}

/**
 * The stroke's auto-masking factors (#auto_mask::calc_vert_factors) of the own vertices of the
 * nodes, by vertex (other vertices keep old values: the kernels only read the dab's). Kept between
 * dabs; only the stroke's thread uses it.
 */
Span<float> dab_automask(const Depsgraph &depsgraph,
                         const Object &object,
                         const Span<bke::pbvh::MeshNode> nodes,
                         const IndexMask &node_mask)
{
  static Array<float> values;
  const SculptSession &ss = *object.runtime->sculpt_session;
  const auto_mask::Cache &automasking = *ss.cache->automasking;
  const int64_t verts_num = bke::pbvh::vert_positions_eval(depsgraph, object).size();
  if (values.size() != verts_num) {
    values.reinitialize(verts_num);
  }
  MutableSpan<float> dst = values;
  bke::sculpt_timing::Scope timing(bke::sculpt_timing::GpuSelect);
  node_mask.foreach_index(
      [&](const int i) {
        const Span<int> verts = nodes[i].verts();
        Array<float, bke::pbvh::MESH_LEAF_LIMIT> factors(verts.size(), 1.0f);
        auto_mask::calc_vert_factors(depsgraph, object, automasking, nodes[i], verts, factors);
        for (const int64_t k : verts.index_range()) {
          dst[verts[k]] = factors[k];
        }
      },
      exec_mode::grain_size(1));
  return values;
}

/** Whether the GPU kernels do the brush's settings (as `sculpt_gpu.mm` checks them). */
bool settings_supported(const Sculpt &sd,
                        const StrokeCache &cache,
                        const Brush &brush,
                        const bool allow_tube = false)
{
  if (eBrushFalloffShape(brush.falloff_shape) != PAINT_FALLOFF_SHAPE_SPHERE &&
      !(allow_tube && eBrushFalloffShape(brush.falloff_shape) == PAINT_FALLOFF_SHAPE_TUBE &&
        !g_switches.no_tube))
  {
    return false;
  }
  if (cache.vc && RV3D_CLIPPING_ENABLED(cache.vc->v3d, cache.vc->rv3d)) {
    return false;
  }
  if ((sd.flags & (SCULPT_LOCK_X | SCULPT_LOCK_Y | SCULPT_LOCK_Z)) ||
      cache.mirror_modifier_clip.flag != 0)
  {
    return false;
  }
  return true;
}

/** Pool buffer `slot` with room for `bytes` (contents undefined). */
id<MTLBuffer> pool_buffer(Shared &s, const int slot, const size_t bytes)
{
  const size_t size = std::max<size_t>(bytes, 16);
  if (s.pool[slot] == nil || s.pool[slot].length < size) {
    s.pool[slot] = nil;
    s.pool[slot] = [s.device newBufferWithLength:size * 2 options:MTLResourceStorageModeShared];
  }
  return s.pool[slot];
}

/** Pool buffer `slot` holding a copy of `data`. */
id<MTLBuffer> pool_upload(Shared &s, const int slot, const void *data, const size_t bytes)
{
  id<MTLBuffer> buffer = pool_buffer(s, slot, bytes);
  if (buffer != nil && bytes > 0) {
    memcpy(buffer.contents, data, bytes);
  }
  return buffer;
}

/**
 * Runs the work and waits for it. With the stage timer on, the GPU's own execution time goes to
 * `gpu_stage` (dense meshes use multires' normals sub-timers for this: `n_til` the brushes' and the
 * area sample's GPU time, `n_ful` the normals', `n_sti` making new wrapped buffers).
 */
void commit_and_wait(id<MTLCommandBuffer> command_buffer,
                     const bke::sculpt_timing::Stage gpu_stage = bke::sculpt_timing::NormalsTiles)
{
  /* A dab's GPU work takes a fraction of a millisecond: watching the command buffer's status wakes
   * up sooner than sleeping in #waitUntilCompleted. Long work still sleeps. (Not a shared event the
   * GPU signals: the CPU reads the GPU's writes right after, and only a completed command buffer
   * promises they are visible. Smooth at mesh boundaries read stale positions that way.) */
  const CFTimeInterval commit_time = CACurrentMediaTime();
  [command_buffer commit];
  while (command_buffer.status < MTLCommandBufferStatusCompleted) {
    if (CACurrentMediaTime() - commit_time > 0.003) {
      [command_buffer waitUntilCompleted];
      break;
    }
  }
  if (g_switches.log && command_buffer.error == nil) {
    /* Development: where a call's time goes (ms): to the driver's scheduling, scheduling, to the
     * GPU's start, the GPU's work, to the wait's end; and the bytes wrapped anew. */
    const CFTimeInterval done_time = CACurrentMediaTime();
    char line[256];
    SNPRINTF(line,
             "dense gpu call %s: prep %.3f total %.3f sched_wait %.3f sched %.3f to_gpu %.3f gpu %.3f "
             "to_done %.3f new_wraps %.1f MB",
             gpu_stage == bke::sculpt_timing::NormalsFull ? "normals" : "brush",
             (commit_time - shared().call_start) * 1e3,
             (done_time - commit_time) * 1e3,
             (command_buffer.kernelStartTime - commit_time) * 1e3,
             (command_buffer.kernelEndTime - command_buffer.kernelStartTime) * 1e3,
             (command_buffer.GPUStartTime - command_buffer.kernelEndTime) * 1e3,
             (command_buffer.GPUEndTime - command_buffer.GPUStartTime) * 1e3,
             (done_time - command_buffer.GPUEndTime) * 1e3,
             double(shared().new_wrap_bytes) / 1e6);
    shared().new_wrap_bytes = 0;
    bke::pbvh::sculpt_debug_log(line);
  }
  if (command_buffer.error != nil) {
    NSLog(@"SHARiT GPU sculpting (mesh): GPU work failed: %@", command_buffer.error);
  }
  else if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.seconds[gpu_stage] += command_buffer.GPUEndTime -
                                                       command_buffer.GPUStartTime;
  }
}

/**
 * The bounds of the parents of `leaves`, from their children's, up to the root where they change.
 * (#bke::pbvh::Tree::flush_bounds_to_parents only handles nodes still tagged dirty, and the brush's
 * own flush, right after its call here, cleared the tags before the GPU's bounds arrived.)
 */
void flush_parent_bounds(bke::pbvh::Tree &pbvh, const Span<int> leaves)
{
  MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  Set<int> nodes_to_update;
  for (const int i : leaves) {
    if (const std::optional<int> parent = nodes[i].parent()) {
      nodes_to_update.add(*parent);
    }
  }
  while (!nodes_to_update.is_empty()) {
    const int node_index = *nodes_to_update.begin();
    nodes_to_update.remove(node_index);
    bke::pbvh::MeshNode &node = nodes[node_index];
    const Bounds<float3> old_bounds = node.bounds_;
    node.bounds_ = bounds::merge(nodes[node.children_offset_].bounds_,
                                 nodes[node.children_offset_ + 1].bounds_);
    const std::optional<int> parent = node.parent();
    if (parent && (node.bounds_.min != old_bounds.min || node.bounds_.max != old_bounds.max)) {
      nodes_to_update.add(*parent);
    }
  }
}

/**
 * A dab's GPU work is done: the nodes' bounds (or, for the Mask brush, their mask flags) from
 * `results` (#mesh_node_bounds, #mesh_mask_flags: one record per task node). Moved nodes' old and
 * new bounds go in `object`'s damage (SHARiT F3; a queued or deferred dab may land outside any
 * damage scope, so the object is given).
 */
void finish_dab(const bool mask,
                const MutableSpan<bke::pbvh::MeshNode> nodes,
                const Span<int> task_nodes,
                id<MTLBuffer> results,
                const Object *object)
{
  bke::sculpt_timing::Scope bounds_timing(bke::sculpt_timing::GpuBounds);
  if (mask) {
    const uint32_t *flags = static_cast<const uint32_t *>(results.contents);
    for (const int64_t k : task_nodes.index_range()) {
      bke::pbvh::MeshNode &node = nodes[task_nodes[k]];
      SET_FLAG_FROM_TEST(node.flag_, flags[k * 2] != 0, bke::pbvh::Node::FullyMasked);
      SET_FLAG_FROM_TEST(node.flag_, flags[k * 2 + 1] != 0, bke::pbvh::Node::FullyUnmasked);
    }
  }
  else {
    const float *bounds = static_cast<const float *>(results.contents);
    Bounds<float3> damage(float3(1.0f), float3(-1.0f));
    for (const int64_t k : task_nodes.index_range()) {
      const float *b = bounds + k * 6;
      bke::pbvh::MeshNode &node = nodes[task_nodes[k]];
      const Bounds<float3> new_bounds(float3(b[0], b[1], b[2]), float3(b[3], b[4], b[5]));
      const Bounds<float3> box = bke::sharit_damage::moved_box_mesh(
          node.bounds_, new_bounds, node.all_verts().size());
      if (bke::sharit_damage::is_valid(box)) {
        damage = bke::sharit_damage::is_valid(damage) ? bounds::merge(damage, box) : box;
      }
      node.bounds_ = new_bounds;
    }
    if (object) {
      bke::sharit_damage::add(*object, damage);
    }
    else {
      bke::sharit_damage::add_current(damage);
    }
  }
  if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.gpu_dabs++;
  }
}

/** Called with the mutex held: the deferred dab's work waited for and finished (its bounds also
 * flushed to the parents, which the brush did with the old ones). */
void wait_pending(Shared &s)
{
  Shared::Pending &pending = s.pending;
  if (pending.command_buffer == nil) {
    return;
  }
  id<MTLCommandBuffer> command_buffer = pending.command_buffer;
  pending.command_buffer = nil;
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    [command_buffer waitUntilCompleted];
  }
  if (command_buffer.error != nil) {
    NSLog(@"SHARiT GPU sculpting (mesh): deferred GPU work failed: %@", command_buffer.error);
  }
  else if (pending.pbvh != nullptr) {
    finish_dab(pending.mask,
               pending.pbvh->nodes<bke::pbvh::MeshNode>(),
               pending.task_nodes,
               pending.results,
               pending.object);
    if (!pending.mask) {
      flush_parent_bounds(*pending.pbvh, pending.task_nodes);
    }
  }
  pending.pbvh = nullptr;
  pending.object = nullptr;
  pending.task_nodes.clear();
  pending.results = nil;
  s.pending_filter = nullptr;
}

enum class Pass {
  Offset,
  Smooth,
  ClayStrips,
  Plane,
  OrigOffset,
  Crease,
  Layer,
  SnakeHook,
  Slide,
  Multiplane,
  /** The Mask brush: writes the mask (`displacement` holds it), not the positions. */
  Mask,
  /** Topology Relax (`DabExtra::iterations` of them). */
  Relax,
  /** Surface Smooth (`DabExtra::iterations`, `DabExtra::laplacian`). */
  SurfaceSmooth,
  /** The Pose brush (`DabExtra::pose_matrices`, `DabExtra::pose_weights`; kernel `mesh_pose`). */
  Pose,
  /** Smooth Mask (`smooth_mask.cc`): writes the mask (`displacement` holds it), its iterations'
   * strengths in `strengths`. */
  SmoothMask,
};

/* -------------------------------------------------------------------- */
/** \name Queued dabs (#mesh_queue_drain)
 * \{ */

/**
 * Queued dabs not landed at most (one more waits for the oldest). Deep enough that the CPU rarely
 * stops for the GPU within a redraw's worth of dabs: a command buffer starts ~0.1 ms after its
 * commit when the GPU was idle, and back to back when it wasn't. With 3, most dabs waited.
 */
constexpr int64_t QUEUE_DEPTH = 16;

/** A shared buffer of at least `bytes` for a queued dab (#Shared::spare). */
id<MTLBuffer> take_buffer(Shared &s, const size_t bytes)
{
  for (const int64_t i : s.spare.index_range()) {
    if (s.spare[i].length >= bytes) {
      id<MTLBuffer> buffer = s.spare[i];
      s.spare.remove_and_reorder(i);
      return buffer;
    }
  }
  size_t length = 4096;
  while (length < bytes) {
    length *= 2;
  }
  return [s.device newBufferWithLength:length options:MTLResourceStorageModeShared];
}

void give_back(Shared &s, id<MTLBuffer> buffer)
{
  if (buffer != nil && s.spare.size() < 48) {
    s.spare.append(buffer);
  }
}

/**
 * Lands the oldest `count` queued dabs, in order: waits for their GPU work, sets their nodes'
 * bounds (a later dab's win), writes their undo fix-ups, then flushes the bounds to the parents.
 */
void queue_land(Shared &s, int64_t count)
{
  count = std::min<int64_t>(count, s.queued.size());
  if (count == 0) {
    return;
  }
  MutableSpan<bke::pbvh::MeshNode> nodes = s.queue_pbvh->nodes<bke::pbvh::MeshNode>();
  for (const int64_t k : IndexRange(count)) {
    Shared::QueuedDab &dab = s.queued[k];
    id<MTLCommandBuffer> command_buffer = dab.command_buffer;
    const double wait_start = CACurrentMediaTime();
    const bool waited = command_buffer.status < MTLCommandBufferStatusCompleted;
    if (waited) {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      [command_buffer waitUntilCompleted];
    }
    if (g_switches.log && command_buffer.error == nil) {
      /* Development: the queued dab's GPU side (ms after its commit): the driver's scheduling
       * start and end, the GPU's start and end; and how long this landing waited for it. */
      char line[256];
      SNPRINTF(line,
               "dense queued land: sched_start %.3f sched_end %.3f gpu_start %.3f gpu_end %.3f (gpu "
               "%.3f) landed %.3f waited %.3f",
               (command_buffer.kernelStartTime - dab.commit_time) * 1e3,
               (command_buffer.kernelEndTime - dab.commit_time) * 1e3,
               (command_buffer.GPUStartTime - dab.commit_time) * 1e3,
               (command_buffer.GPUEndTime - dab.commit_time) * 1e3,
               (command_buffer.GPUEndTime - command_buffer.GPUStartTime) * 1e3,
               (wait_start - dab.commit_time) * 1e3,
               waited ? (CACurrentMediaTime() - wait_start) * 1e3 : 0.0);
      bke::pbvh::sculpt_debug_log(line);
    }
    if (command_buffer.error != nil) {
      NSLog(@"SHARiT GPU sculpting (mesh): queued GPU work failed: %@", command_buffer.error);
    }
    else {
      finish_dab(false, nodes, dab.task_nodes, dab.results, s.queue_object);
      if (bke::sculpt_timing::enabled()) {
        bke::sculpt_timing::g_totals.seconds[bke::sculpt_timing::NormalsTiles] +=
            command_buffer.GPUEndTime - command_buffer.GPUStartTime;
      }
      if (!dab.fix_targets.is_empty()) {
        const float3 *src = static_cast<const float3 *>(dab.fix_out.contents);
        for (const std::pair<float3 *, int64_t> &target : dab.fix_targets) {
          std::copy(src, src + target.second, target.first);
          src += target.second;
        }
      }
    }
    s.landed_seq = dab.seq;
    s.unflushed.extend(dab.task_nodes);
    give_back(s, dab.tasks);
    give_back(s, dab.results);
    give_back(s, dab.fix_verts);
    give_back(s, dab.fix_out);
  }
  s.queued.remove(0, count);
}

/** Lands the queued dabs whose GPU work is already done, oldest first, without waiting. */
void queue_land_completed(Shared &s)
{
  int64_t count = 0;
  while (count < s.queued.size() &&
         s.queued[count].command_buffer.status >= MTLCommandBufferStatusCompleted)
  {
    count++;
  }
  queue_land(s, count);
}

void queue_drain_all(Shared &s)
{
  if (!s.queued.is_empty()) {
    s.queue_stats[1]++;
    queue_land(s, s.queued.size());
  }
  if (!s.unflushed.is_empty()) {
    /* The parents' bounds of every node landed since the last drain (nothing reads them between:
     * whatever does drains first). */
    flush_parent_bounds(*s.queue_pbvh, s.unflushed);
    s.unflushed.clear();
  }
}

/** The queue's per-node state for this tree and stroke. */
void ensure_queue_nodes(Shared &s, const Span<bke::pbvh::MeshNode> nodes, const bool new_stroke)
{
  if (s.queue_tree != nodes.data() || s.node_written.size() != nodes.size()) {
    BLI_assert(s.queued.is_empty());
    s.node_written = Array<uint64_t>(nodes.size(), 0);
    s.node_fix = Array<uint64_t>(nodes.size(), 0);
    s.node_seen = BitVector<>(nodes.size(), false);
    s.queue_tree = nodes.data();
  }
  else if (new_stroke) {
    s.node_seen.fill(false);
  }
}

/** Per vertex, the node owning it (#Shared::vert_owner). */
void ensure_vert_owner(Shared &s, const Span<bke::pbvh::MeshNode> nodes, const int64_t verts_num)
{
  if (s.owner_tree == nodes.data() && s.vert_owner.size() == verts_num) {
    return;
  }
  s.vert_owner = Array<int>(verts_num, -1);
  threading::isolate_task([&] {
    threading::parallel_for(nodes.index_range(), 64, [&](const IndexRange range) {
      for (const int i : range) {
        for (const int vert : nodes[i].verts()) {
          s.vert_owner[vert] = i;
        }
      }
    });
  });
  s.owner_tree = nodes.data();
}

/** Whether a queued dab after `since` moved any of node `i`'s shared vertices (another node's
 * own). */
bool shared_written_after(const Shared &s,
                          const Span<bke::pbvh::MeshNode> nodes,
                          const int i,
                          const uint64_t since)
{
  /* The caller made #Shared::vert_owner for this tree (#ensure_vert_owner). */
  BLI_assert(s.owner_tree == nodes.data());
  const bke::pbvh::MeshNode &node = nodes[i];
  for (const int vert : node.all_verts().drop_front(node.verts().size())) {
    const int owner = s.vert_owner[vert];
    if (owner >= 0 && s.node_written[owner] > since) {
      return true;
    }
  }
  return false;
}

/**
 * The nodes of a dab touched for the first time this stroke (their undo copies were made by this
 * dab's push), and of those, the ones whose shared vertices a queued dab may still have been
 * moving when the copy was made: their undo positions of those vertices, to copy again.
 */
struct NewNodes {
  Vector<int> seen;
  Vector<int> fix_nodes;
  Vector<int> fix_verts;
  Vector<std::pair<float3 *, int64_t>> fix_targets;
};

NewNodes new_nodes(Shared &s,
                   const Object &object,
                   const Span<bke::pbvh::MeshNode> nodes,
                   const IndexMask &node_mask,
                   const int64_t verts_num)
{
  NewNodes result;
  /* The push came after the last call into the module ended: only dabs not landed then can have
   * been unfinished. */
  const bool any_unlanded = s.queue_seq > s.landed_at_call;
  if (any_unlanded) {
    ensure_vert_owner(s, nodes, verts_num);
  }
  node_mask.foreach_index([&](const int i) {
    if (s.node_seen[i]) {
      return;
    }
    result.seen.append(i);
    if (!any_unlanded || !shared_written_after(s, nodes, i, s.landed_at_call)) {
      return;
    }
    const std::optional<OrigPositionData> orig = orig_position_data_lookup_mesh_all_verts(
        object, nodes[i]);
    const Span<int> all = nodes[i].all_verts();
    if (!orig || orig->positions.size() != all.size()) {
      return;
    }
    const int64_t unique = nodes[i].verts().size();
    const Span<int> shared_verts = all.drop_front(unique);
    result.fix_nodes.append(i);
    result.fix_targets.append(
        {const_cast<float3 *>(orig->positions.data()) + unique, shared_verts.size()});
    result.fix_verts.extend(shared_verts);
  });
  return result;
}

/** #new_nodes after the queue drained: the shared vertices copied again from the positions now
 * (nothing has moved them since the push). */
void settle_new_nodes_now(Shared &s,
                          const Object &object,
                          const Span<bke::pbvh::MeshNode> nodes,
                          const Span<float3> positions,
                          const IndexMask &node_mask)
{
  NewNodes fresh = new_nodes(s, object, nodes, node_mask, positions.size());
  const int *vert = fresh.fix_verts.data();
  for (const std::pair<float3 *, int64_t> &target : fresh.fix_targets) {
    for (const int64_t k : IndexRange(target.second)) {
      target.first[k] = positions[vert[k]];
    }
    vert += target.second;
  }
  for (const int i : fresh.seen) {
    s.node_seen[i].set();
  }
}

void queue_wait_hook(const bool /*positions_will_change*/)
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  queue_drain_all(s);
}

/**
 * A raycast or nearest search of the original positions: drained first if the ray meets a node
 * whose undo fix-up hasn't landed, or an untouched node (read at its current positions) with
 * shared vertices a queued dab is moving. A nearest search may visit any node: drained.
 */
void queue_ray_hook(const bke::pbvh::Tree &pbvh,
                    const float3 &ray_start,
                    const float3 &ray_normal,
                    const bool nearest)
{
  if (pbvh.type() != bke::pbvh::Type::Mesh) {
    /* Multires grids share no vertices (and their own queue drains itself). */
    return;
  }
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  if (s.queued.is_empty() || &pbvh != s.queue_pbvh) {
    return;
  }
  if (nearest) {
    s.queue_stats[3]++;
    queue_drain_all(s);
    return;
  }
  queue_land_completed(s);
  if (s.queued.is_empty()) {
    return;
  }
  const Span<bke::pbvh::MeshNode> nodes = s.queue_pbvh->nodes<bke::pbvh::MeshNode>();
  /* Untouched nodes are judged by their shared vertices' owners. */
  ensure_vert_owner(s, nodes, s.queue_positions_num);
  IsectRayAABB_Precalc ray;
  isect_ray_aabb_v3_precalc(&ray, ray_start, ray_normal);
  /* Self-check (`sculpt_verify_`): what the raycast reads of the nodes it may visit (touched ones'
   * undo positions, untouched ones' positions), before and after draining anyway. */
  Vector<std::pair<const float3 *, float3>> verify_reads;
  for (const int i : nodes.index_range()) {
    const bke::pbvh::MeshNode &node = nodes[i];
    if (!(node.flag_ & bke::pbvh::Node::Leaf)) {
      continue;
    }
    float distance;
    if (!isect_ray_aabb_v3(&ray, node.bounds_orig_.min, node.bounds_orig_.max, &distance)) {
      continue;
    }
    if (s.node_fix[i] > s.landed_seq ||
        (!s.node_seen[i] && shared_written_after(s, nodes, i, s.landed_seq)))
    {
      s.queue_stats[3]++;
      queue_drain_all(s);
      return;
    }
    if (g_switches.verify) {
      const std::optional<OrigPositionData> orig =
          s.node_seen[i] ? orig_position_data_lookup_mesh_all_verts(*s.queue_object, node) :
                           std::nullopt;
      const Span<int> all = node.all_verts();
      for (const int64_t k : all.index_range()) {
        const float3 *read = (orig && orig->positions.size() == all.size()) ?
                                 &orig->positions[k] :
                                 s.queue_positions + all[k];
        verify_reads.append({read, *read});
      }
    }
  }
  if (g_switches.verify && !verify_reads.is_empty()) {
    queue_drain_all(s);
    int64_t changed = 0;
    for (const std::pair<const float3 *, float3> &read : verify_reads) {
      changed += (*read.first != read.second) ? 1 : 0;
    }
    char line[160];
    SNPRINTF(line,
             "dense queue verify: ray read %lld values, %lld changed by queued work (should be 0)",
             (long long)verify_reads.size(),
             (long long)changed);
    bke::pbvh::sculpt_debug_log(line);
  }
}

/** Whether this dab can be queued: its stroke reads only original positions until the queue
 * drains (Accumulate off), and nothing in the dab reads the moved positions on the CPU. */
bool queue_wanted(const Brush &brush, const Pass pass, const StrokeCache &cache)
{
  if (g_switches.queue_off || g_switches.off || cache.accum) {
    return false;
  }
  if (!ELEM(pass, Pass::Offset, Pass::OrigOffset, Pass::Crease)) {
    return false;
  }
  if (!ELEM(brush.sculpt_brush_type,
            SCULPT_BRUSH_TYPE_DRAW,
            SCULPT_BRUSH_TYPE_INFLATE,
            SCULPT_BRUSH_TYPE_DRAW_SHARP,
            SCULPT_BRUSH_TYPE_CREASE,
            SCULPT_BRUSH_TYPE_BLOB))
  {
    return false;
  }
  if (cache.automasking || brush.autosmooth_factor > 0.0f ||
      BKE_brush_has_cube_tip(&brush, PaintMode::Sculpt) ||
      brush.deform_target == BRUSH_DEFORM_TARGET_CLOTH_SIM ||
      brush_uses_vector_displacement(brush))
  {
    return false;
  }
  return true;
}

/** \} */


/** What some passes take besides #mesh_dab's arguments. */
struct DabExtra {
  /** Layer with a persistent base: its positions and normals, by vertex. */
  Span<float3> base_positions;
  Span<float3> base_normals;
  /** Surface Smooth: the stroke's Laplacian displacements, by vertex. */
  MutableSpan<float3> laplacian;
  /** Relax, Surface Smooth: iterations. */
  int iterations = 0;
  /** A fused plane dab (#mesh_plane_fused_dab). */
  struct FusedDab *fused = nullptr;
  /** Pose: the segments' matrices (#PoseGpuSegments::matrices) and each segment's weights, by
   * vertex. */
  Span<float> pose_matrices;
  Span<Span<float>> pose_weights;
  /** Enhance Details (mode 6 of the offset pass): the stroke's detail directions, by vertex. */
  Span<float3> detail_directions;
  /** Draw Vector Displacement (mode 7 of the offset pass; for its switch). */
  bool vdm = false;
};

/**
 * A plane brush's dab in one submission: the area sample over `sample_mask`, the plane from it
 * (the kernel `mesh_fused_plane`, which writes it into the brush pass's parameters), the brush
 * pass, the bounds. `before_bounds` runs after the GPU is done and before the nodes get their new
 * bounds, with the module's lock held (it must not call into the module).
 */
struct FusedDab {
  MeshFusedKind kind = MeshFusedKind::Plane;
  const IndexMask *sample_mask = nullptr;
  AreaParamsCPU area{};
  FusedParamsCPU plane{};
  MeshFusedResult *result = nullptr;
  FunctionRef<void(const MeshFusedResult &)> before_bounds;
};

void set_mat(Params &params, const float4x4 &mat)
{
  for (int col = 0; col < 4; col++) {
    for (int row = 0; row < 3; row++) {
      params.mat[col * 3 + row] = mat[col][row];
    }
  }
}

/**
 * A dab on the GPU: the brush pass (or Smooth's iterations), then the nodes' bounds. `setup`
 * fills the pass's own parameters. False: nothing moved, run the CPU path.
 */
bool mesh_dab(const Depsgraph &depsgraph,
              const Sculpt &sd,
              Object &object,
              const Brush &brush,
              const IndexMask &node_mask,
              const Pass pass,
              const int64_t min_verts,
              const float3 &offset,
              const Span<float> strengths,
              const bool needs_normals,
              const FunctionRef<void(Params &)> setup,
              const MutableSpan<float> displacement = {},
              const DabExtra &extra = {})
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  /* Development log (`gpu_dense_log_`): when each part of the call's CPU work ended. */
  double marks[8] = {CACurrentMediaTime(), 0, 0, 0, 0, 0, 0, 0};
  note_stroke(*ss.cache, true);
  /* Queued (#mesh_queue_drain), or else the queue drains first. Either way the nodes this dab
   * touches for the first time had their undo copies made by its push, before this call: if
   * queued dabs may still have been moving their shared vertices then, those are copied again,
   * by this dab's GPU work in queue order, or (the queue drained, nothing moved them since) now.
   * A queued dab that is declined below drains and does the same before the CPU takes it. */
  const bool queue = extra.fused == nullptr && queue_wanted(brush, pass, *ss.cache);
  struct CallEnd {
    Object &object;
    const IndexMask &node_mask;
    bool settle = false;
    ~CallEnd()
    {
      Shared &s = shared();
      std::lock_guard lock(s.mutex);
      if (settle) {
        queue_drain_all(s);
        const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
        const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
        ensure_queue_nodes(s, nodes, std::exchange(s.queue_new_stroke, false));
        settle_new_nodes_now(
            s, object, nodes, id_cast<const Mesh *>(object.data)->vert_positions(), node_mask);
      }
      s.landed_at_call = s.landed_seq;
    }
  } call_end{object, node_mask};
  if (!queue) {
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    queue_drain_all(s);
    const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
    const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
    ensure_queue_nodes(s, nodes, std::exchange(s.queue_new_stroke, false));
    settle_new_nodes_now(
        s, object, nodes, id_cast<const Mesh *>(object.data)->vert_positions(), node_mask);
  }
  else {
    /* Until the dab is queued: declined, it drains and settles at the call's end. */
    call_end.settle = true;
  }
  if (g_switches.unshare) {
    /* Before the switch below: the CPU-forced run too. At every dab (taking them again is free):
     * a brush may skip a stroke's first steps (topology relax does). */
    id_cast<Mesh *>(object.data)->vert_positions_for_write();
  }
  /* (The per-brush switches here, after #note_stroke has read them at the stroke's first step.) */
  if (node_mask.is_empty() || g_switches.off || (pass == Pass::Relax && !g_switches.relax) ||
      (pass == Pass::SmoothMask && g_switches.no_smooth_mask) ||
      (!extra.detail_directions.is_empty() && g_switches.no_enhance) ||
      (extra.vdm && g_switches.no_vdm) ||
      (pass == Pass::Pose && g_switches.no_pose))
  {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  /* The tube falloff: the passes whose kernels measure with #brush_distance, for the brushes whose
   * CPU code measures with #calc_brush_distances and the brush's falloff shape. */
  const bool allow_tube = extra.fused == nullptr &&
                          ((pass == Pass::Offset &&
                            ELEM(brush.sculpt_brush_type,
                                 SCULPT_BRUSH_TYPE_DRAW,
                                 SCULPT_BRUSH_TYPE_INFLATE,
                                 SCULPT_BRUSH_TYPE_CLAY)) ||
                           (pass == Pass::OrigOffset &&
                            ELEM(brush.sculpt_brush_type,
                                 SCULPT_BRUSH_TYPE_GRAB,
                                 SCULPT_BRUSH_TYPE_DRAW_SHARP)));
  /* (Smooth with the tube falloff differs from the CPU by ~2e-4 on the checker mesh: on the CPU
   * until that is understood.) */
  if (!settings_supported(sd, cache, brush, allow_tube)) {
    return false;
  }
  /* The brush texture (#calc_brush_texture_factors), in the passes whose CPU code applies it;
   * textures the GPU can't sample exactly stay on the CPU. */
  TextureParams texture{};
  TextureImage texture_image;
  if (pass != Pass::Multiplane) {
    if (!texture_params(brush, ss, texture, texture_image)) {
      return false;
    }
    if (texture.enabled != 0 && g_switches.no_texture) {
      return false;
    }
  }
  /* Shape keys and deforming modifiers stay on the CPU (#PositionDeformData::deform). */
  if (!ss.deform_imats.is_empty() || ShapeKeyData::from_object(object).has_value()) {
    return false;
  }
  if (ELEM(pass, Pass::Smooth, Pass::Relax) && !ss.boundary_info_cache) {
    return false;
  }
  if (!(queue && g_switches.queue_any) &&
      !dab_big_enough(mask_verts_num(bke::object::pbvh_get(object)->nodes<bke::pbvh::MeshNode>(),
                                     node_mask),
                      queue ? std::min(min_verts, GPU_MIN_VERTS_QUEUED) : min_verts))
  {
    return false;
  }

  marks[1] = CACurrentMediaTime();
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  if (ELEM(pass, Pass::Smooth, Pass::Relax) && !g_switches.boundary) {
    /* Decide before anything below takes the positions for writing: a declined dab must leave
     * the mesh as the CPU path would find it (taking them un-shares them, and the CPU path's first
     * dab then reads different "evaluated" positions in its later iterations). */
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    const MutableSpan<bke::pbvh::MeshNode> nodes = bke::object::pbvh_get(object)
                                                        ->nodes<bke::pbvh::MeshNode>();
    if (!shared_ensure(s) || !ensure_node_verts(s, nodes, node_mask)) {
      return false;
    }
    const BitVector<> &boundary = ss.boundary_info_cache->verts;
    bool any_boundary = false;
    node_mask.foreach_index([&](const int i) {
      if (s.node_boundary[i] == -1) {
        bool found = false;
        if (!boundary.is_empty()) {
          for (const int vert : nodes[i].verts()) {
            if (boundary[vert]) {
              found = true;
              break;
            }
          }
        }
        s.node_boundary[i] = found ? 1 : 0;
      }
      any_boundary |= s.node_boundary[i] == 1;
    });
    if (any_boundary) {
      return false;
    }
  }
  Mesh &mesh = *id_cast<Mesh *>(object.data);
  /* As the CPU path: positions not shared with other meshes (#PositionDeformData), and with no
   * deforming modifiers the evaluated positions are the mesh's own. */
  MutableSpan<float3> positions;
  if (ELEM(pass, Pass::Mask, Pass::SmoothMask)) {
    /* Only read (the Mask brush doesn't move vertices): not taken for writing, which could copy
     * them. */
    const Span<float3> eval = bke::pbvh::vert_positions_eval(depsgraph, object);
    positions = MutableSpan<float3>(const_cast<float3 *>(eval.data()), eval.size());
  }
  else {
    const PositionDeformData position_data(depsgraph, object);
    positions = bke::pbvh::vert_positions_eval_for_write(depsgraph, object);
    if (positions.data() != mesh.vert_positions().data() ||
        position_data.eval.data() != positions.data())
    {
      return false;
    }
  }
  if (queue) {
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    if (!s.queued.is_empty() &&
        (positions.data() != s.queue_positions || positions.size() != s.queue_positions_num))
    {
      /* Taking the positions for writing copied them (they were shared) while queued dabs write
       * the old array, which the other user keeps: those finish, and their moves are carried
       * over. (Not expected: whatever shares them, the depsgraph's evaluation, drains first.) */
      const float3 *old_positions = s.queue_positions;
      const bool same_size = positions.size() == s.queue_positions_num;
      queue_drain_all(s);
      if (same_size && old_positions != nullptr) {
        std::copy(old_positions, old_positions + positions.size(), positions.data());
      }
      bke::pbvh::sculpt_debug_log("dense queue: the positions array changed while queued");
    }
  }
  const bool front_face = (brush.flag & BRUSH_FRONTFACE) != 0;
  const Span<float3> normals = (front_face || needs_normals) ?
                                   bke::pbvh::vert_normals_eval(depsgraph, object) :
                                   Span<float3>();
  if ((front_face || needs_normals) && normals.size() != positions.size()) {
    return false;
  }
  const MeshAttributeData attribute_data(mesh);
  const bool use_mask = !attribute_data.mask.is_empty();
  const bool use_hide_vert = !attribute_data.hide_vert.is_empty();
  const bool use_hide_poly = !attribute_data.hide_poly.is_empty();

  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  /* Auto-masking: its factors for the dab's vertices, on the CPU, before the module's lock (the
   * auto-masking code may look at normals, whose update goes through this module). */
  const Span<float> automask_values = cache.automasking ?
                                          dab_automask(depsgraph, object, nodes, node_mask) :
                                          Span<float>();
  marks[2] = CACurrentMediaTime();
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || !begin_call(s, cache) || !ensure_node_verts(s, nodes, node_mask)) {
      return false;
    }
    Vector<Task> tasks;
    Vector<int> task_nodes;
    tasks.reserve(node_mask.size());
    task_nodes.reserve(node_mask.size());
    int64_t verts_num = 0;
    node_mask.foreach_index([&](const int i) {
      const int64_t total = s.node_first[i + 1] - s.node_first[i];
      if (total == 0) {
        return;
      }
      tasks.append({uint32_t(s.node_first[i]),
                    uint32_t(s.node_unique[i]),
                    uint32_t(total),
                    uint32_t(s.node_unique_first[i])});
      task_nodes.append(i);
      verts_num += s.node_unique[i];
    });
    if (tasks.is_empty()) {
      return false;
    }
    /* A fused plane dab: the area sample's nodes (the current positions and normals: only
     * strokes that accumulate are fused). */
    Vector<Task> sample_tasks;
    if (extra.fused) {
      const IndexMask &sample_mask = *extra.fused->sample_mask;
      if (s.deferred || !ensure_node_verts(s, nodes, sample_mask)) {
        return false;
      }
      sample_tasks.reserve(sample_mask.size());
      sample_mask.foreach_index([&](const int i) {
        if (s.node_unique[i] > 0) {
          sample_tasks.append({uint32_t(s.node_first[i]),
                               uint32_t(s.node_unique[i]),
                               0u,
                               uint32_t(s.node_unique_first[i])});
        }
      });
      if (sample_tasks.is_empty()) {
        return false;
      }
    }

    /* Smooth, Relax: vertices on a mesh boundary keep the CPU's boundary rules. */
    Vector<int> boundary_verts;
    if (ELEM(pass, Pass::Smooth, Pass::Relax)) {
      const BitVector<> &boundary = ss.boundary_info_cache->verts;
      bool any_boundary = false;
      for (const int i : task_nodes) {
        if (s.node_boundary[i] == -1) {
          bool found = false;
          if (!boundary.is_empty()) {
            for (const int vert : nodes[i].verts()) {
              if (boundary[vert]) {
                found = true;
                break;
              }
            }
          }
          s.node_boundary[i] = found ? 1 : 0;
        }
        any_boundary |= s.node_boundary[i] == 1;
      }
      if (any_boundary && !g_switches.boundary) {
        return false;
      }
      if (any_boundary) {
        /* The CPU moves those vertices (#boundary_smooth_moves, #boundary_relax_moves), the GPU
         * the others. */
        for (const int i : task_nodes) {
          if (s.node_boundary[i] == 1) {
            for (const int vert : nodes[i].verts()) {
              if (boundary[vert]) {
                boundary_verts.append(vert);
              }
            }
          }
        }
      }
    }

    marks[3] = CACurrentMediaTime();
    size_t positions_offset = 0, normals_offset = 0, mask_offset = 0, hide_vert_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(s, positions.as_span(), positions_offset);
    if (positions_buffer == nil) {
      return false;
    }
    id<MTLBuffer> normals_buffer = normals.is_empty() ? positions_buffer :
                                                        wrap(s, normals, normals_offset);
    id<MTLBuffer> mask_buffer = ELEM(pass, Pass::Mask, Pass::SmoothMask) ?
                                    (displacement.size() == positions.size() ?
                                         wrap(s, displacement.as_span(), mask_offset) :
                                         nil) :
                                use_mask ? wrap(s, Span<float>(attribute_data.mask), mask_offset) :
                                           positions_buffer;
    id<MTLBuffer> hide_vert_buffer = use_hide_vert ?
                                         wrap(s, Span<bool>(attribute_data.hide_vert),
                                              hide_vert_offset) :
                                         positions_buffer;
    size_t automask_offset = 0;
    id<MTLBuffer> automask_buffer = automask_values.is_empty() ?
                                        positions_buffer :
                                        wrap(s, automask_values, automask_offset);
    size_t texture_offset = 0;
    id<MTLBuffer> texture_buffer = texture.enabled == 0 ? positions_buffer :
                                                          wrap(s,
                                                               texture_image.data,
                                                               texture_image.size,
                                                               texture_offset);
    if (normals_buffer == nil || mask_buffer == nil || hide_vert_buffer == nil ||
        automask_buffer == nil || texture_buffer == nil)
    {
      return false;
    }

    marks[4] = CACurrentMediaTime();
    Params params{};
    for (int i = 0; i < 3; i++) {
      params.location[i] = cache.location_symm[i];
      params.offset[i] = offset[i];
      params.view_normal[i] = cache.view_normal_symm[i];
    }
    params.radius = cache.radius;
    params.hardness = cache.hardness;
    params.front_face = front_face ? 1 : 0;
    params.curve_preset = brush.curve_distance_falloff_preset;
    /* The Mask brush's factor leaves the mask out (#fill_factor_from_hide). */
    params.use_mask = (use_mask && !ELEM(pass, Pass::Mask, Pass::SmoothMask)) ? 1 : 0;
    params.use_hide_vert = use_hide_vert ? 1 : 0;
    params.lut_size = CURVE_LUT_SIZE;
    params.strength = 1.0f;
    params.use_hide_poly = use_hide_poly ? 1 : 0;
    params.use_automask = automask_values.is_empty() ? 0 : 1;
    params.tex = texture;
    if (eBrushFalloffShape(brush.falloff_shape) == PAINT_FALLOFF_SHAPE_TUBE) {
      params.tube = 1;
      for (int i = 0; i < 3; i++) {
        params.tube_normal[i] = cache.view_normal_symm[i];
      }
    }
    if (setup) {
      setup(params);
    }
    static float lut[CURVE_LUT_SIZE];
    if (eBrushCurvePreset(brush.curve_distance_falloff_preset) == BRUSH_CURVE_CUSTOM) {
      for (int i = 0; i < CURVE_LUT_SIZE; i++) {
        lut[i] = BKE_curvemapping_evaluateF(
            brush.curve_distance_falloff, 0, float(i) / float(CURVE_LUT_SIZE - 1));
      }
    }

    /* Queued: its own task and bounds buffers (the pool's serve the next call), and the undo
     * fix-ups of the nodes it touches first, gathered before its brush kernels. */
    NewNodes fresh;
    id<MTLBuffer> task_buffer = nil, bounds_buffer = nil, fix_verts_buffer = nil,
                  fix_out_buffer = nil;
    if (queue) {
      ensure_queue_nodes(s, nodes, std::exchange(s.queue_new_stroke, false));
      fresh = new_nodes(s, object, nodes, node_mask, positions.size());
      if (g_switches.verify && !s.queued.is_empty()) {
        /* Self-check: the new nodes left without a fix-up hold their shared vertices' positions
         * as of now (all queued work done, this dab not yet). */
        queue_drain_all(s);
        int64_t checked = 0, wrong = 0;
        for (const int i : fresh.seen) {
          if (fresh.fix_nodes.contains(i)) {
            continue;
          }
          const std::optional<OrigPositionData> orig = orig_position_data_lookup_mesh_all_verts(
              object, nodes[i]);
          const Span<int> all = nodes[i].all_verts();
          if (!orig || orig->positions.size() != all.size()) {
            continue;
          }
          for (const int64_t k : all.index_range().drop_front(nodes[i].verts().size())) {
            checked++;
            wrong += (orig->positions[k] != positions[all[k]]) ? 1 : 0;
          }
        }
        char line[160];
        SNPRINTF(line,
                 "dense queue verify: push %lld shared values without a fix-up, %lld stale "
                 "(should be 0)",
                 (long long)checked,
                 (long long)wrong);
        bke::pbvh::sculpt_debug_log(line);
      }
      task_buffer = take_buffer(s, tasks.size() * sizeof(Task));
      bounds_buffer = take_buffer(s, tasks.size() * 6 * sizeof(float));
      if (task_buffer != nil) {
        memcpy(task_buffer.contents, tasks.data(), tasks.size() * sizeof(Task));
      }
      if (!fresh.fix_verts.is_empty()) {
        fix_verts_buffer = take_buffer(s, fresh.fix_verts.size() * sizeof(int));
        fix_out_buffer = take_buffer(s, fresh.fix_verts.size() * sizeof(float3));
        if (fix_verts_buffer == nil || fix_out_buffer == nil) {
          return false;
        }
        memcpy(fix_verts_buffer.contents,
               fresh.fix_verts.data(),
               fresh.fix_verts.size() * sizeof(int));
      }
    }
    else {
      task_buffer = pool_upload(s, 0, tasks.data(), tasks.size() * sizeof(Task));
      bounds_buffer = pool_buffer(s, 1, tasks.size() * 6 * sizeof(float));
    }
    if (task_buffer == nil || bounds_buffer == nil) {
      return false;
    }
    marks[5] = CACurrentMediaTime();
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    if (fix_verts_buffer != nil) {
      id<MTLComputeCommandEncoder> gather = [command_buffer computeCommandEncoder];
      const uint32_t count = uint32_t(fresh.fix_verts.size());
      [gather setBuffer:positions_buffer offset:positions_offset atIndex:0];
      [gather setBuffer:fix_verts_buffer offset:0 atIndex:1];
      [gather setBuffer:fix_out_buffer offset:0 atIndex:2];
      [gather setBytes:&count length:sizeof(count) atIndex:3];
      [gather setComputePipelineState:s.gather_pipeline];
      const NSUInteger width = group_threads(s.gather_pipeline);
      [gather dispatchThreadgroups:MTLSizeMake((count + width - 1) / width, 1, 1)
             threadsPerThreadgroup:MTLSizeMake(width, 1, 1)];
      [gather endEncoding];
    }
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    /* A fused plane dab: the brush pass reads its parameters from a buffer, which the plane's
     * kernel completes (a serial encoder: each dispatch sees the last one's writes). */
    id<MTLBuffer> fused_params_buffer = nil, fused_result_buffer = nil;
    float3 verify_no(0.0f), verify_co(0.0f);
    if (extra.fused) {
      FusedDab &fused = *extra.fused;
      fused.area.use_hide_vert = use_hide_vert ? 1 : 0;
      fused.plane.task_count = uint32_t(sample_tasks.size());
      id<MTLBuffer> sample_task_buffer = pool_upload(
          s, 4, sample_tasks.data(), sample_tasks.size() * sizeof(Task));
      id<MTLBuffer> sums_buffer = pool_buffer(s, 5, sample_tasks.size() * 16 * sizeof(float));
      fused_params_buffer = pool_upload(s, 6, &params, sizeof(params));
      fused_result_buffer = pool_buffer(s, 7, 8 * sizeof(float));
      if (sample_task_buffer == nil || sums_buffer == nil || fused_params_buffer == nil ||
          fused_result_buffer == nil || normals.is_empty())
      {
        [encoder endEncoding];
        return false;
      }
      if (g_switches.verify) {
        /* Self-check: the sample summed here (in double, as #calc_area_normal_and_center_node_mesh
         * weighs it), compared with the GPU's after the wait. */
        double v[16] = {};
        const float3 location(fused.area.location);
        const float3 view_normal(fused.area.view_normal);
        const auto weight = [](const float distance, const float radius_inv) {
          const float p = 1.0f - distance * radius_inv;
          return std::clamp(3.0f * p * p - 2.0f * p * p * p, 0.0f, 1.0f);
        };
        fused.sample_mask->foreach_index([&](const int i) {
          for (const int vert : nodes[i].verts()) {
            if (use_hide_vert && attribute_data.hide_vert[vert]) {
              continue;
            }
            const float3 &position = positions[vert];
            const float distance_sq = math::distance_squared(location, position);
            const bool needs_normal = distance_sq <= fused.area.normal_radius_sq;
            const bool needs_center = distance_sq <= fused.area.position_radius_sq;
            if (!needs_normal && !needs_center) {
              continue;
            }
            const float distance = std::sqrt(distance_sq);
            const int flip = math::dot(view_normal, normals[vert]) <= 0.0f ? 1 : 0;
            if (needs_center) {
              const float afactor = weight(distance, fused.area.position_radius_inv);
              const float3 co = location + (position - location) * (1.0f - afactor);
              v[flip * 3] += co.x;
              v[flip * 3 + 1] += co.y;
              v[flip * 3 + 2] += co.z;
              v[6 + flip] += 1.0;
            }
            if (needs_normal) {
              const float3 no = normals[vert] * weight(distance, fused.area.normal_radius_inv);
              v[8 + flip * 3] += no.x;
              v[8 + flip * 3 + 1] += no.y;
              v[8 + flip * 3 + 2] += no.z;
            }
          }
        });
        verify_co = location;
        for (const int side : {0, 1}) {
          if (v[6 + side] != 0.0) {
            verify_co = float3(float(v[side * 3]), float(v[side * 3 + 1]), float(v[side * 3 + 2])) *
                        (1.0f / float(v[6 + side]));
            break;
          }
        }
        for (const int side : {0, 1}) {
          verify_no = float3(
              float(v[8 + side * 3]), float(v[9 + side * 3]), float(v[10 + side * 3]));
          if (normalize_v3(verify_no) != 0.0f) {
            break;
          }
        }
      }
      [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
      [encoder setBuffer:normals_buffer offset:normals_offset atIndex:1];
      [encoder setBuffer:sample_task_buffer offset:0 atIndex:3];
      [encoder setBytes:&fused.area length:sizeof(fused.area) atIndex:4];
      [encoder setBuffer:sums_buffer offset:0 atIndex:6];
      [encoder setBuffer:s.node_verts offset:0 atIndex:7];
      [encoder setBuffer:hide_vert_buffer offset:hide_vert_offset atIndex:8];
      /* The original arrays (unread: the tasks sample the current ones). */
      [encoder setBuffer:positions_buffer offset:positions_offset atIndex:9];
      [encoder setBuffer:positions_buffer offset:positions_offset atIndex:10];
      [encoder setComputePipelineState:s.area_pipeline];
      [encoder dispatchThreadgroups:MTLSizeMake(sample_tasks.size(), 1, 1)
              threadsPerThreadgroup:MTLSizeMake(group_threads(s.area_pipeline), 1, 1)];
      [encoder setBuffer:sums_buffer offset:0 atIndex:0];
      [encoder setBytes:&fused.plane length:sizeof(fused.plane) atIndex:1];
      [encoder setBuffer:fused_params_buffer offset:0 atIndex:2];
      [encoder setBuffer:fused_result_buffer offset:0 atIndex:3];
      [encoder setComputePipelineState:s.fused_plane_pipeline];
      [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1)
              threadsPerThreadgroup:MTLSizeMake(group_threads(s.fused_plane_pipeline), 1, 1)];
    }
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:normals_buffer offset:normals_offset atIndex:1];
    [encoder setBuffer:mask_buffer offset:mask_offset atIndex:2];
    [encoder setBuffer:task_buffer offset:0 atIndex:3];
    [encoder setBytes:lut length:sizeof(lut) atIndex:5];
    [encoder setBuffer:s.node_verts offset:0 atIndex:7];
    [encoder setBuffer:hide_vert_buffer offset:hide_vert_offset atIndex:8];
    [encoder setBuffer:automask_buffer offset:automask_offset atIndex:17];
    [encoder setBuffer:texture_buffer offset:texture_offset atIndex:18];
    const MTLSize groups = MTLSizeMake(tasks.size(), 1, 1);

    if (ELEM(pass,
             Pass::Offset,
             Pass::ClayStrips,
             Pass::Plane,
             Pass::Crease,
             Pass::SnakeHook,
             Pass::Multiplane))
    {
      id<MTLComputePipelineState> pipeline = pass == Pass::ClayStrips ? s.clay_strips_pipeline :
                                             pass == Pass::Plane      ? s.plane_pipeline :
                                             pass == Pass::Crease     ? s.crease_pipeline :
                                             pass == Pass::SnakeHook  ? s.snake_hook_pipeline :
                                             pass == Pass::Multiplane ? s.multiplane_pipeline :
                                                                        s.offset_pipeline;
      if (fused_params_buffer != nil) {
        [encoder setBuffer:fused_params_buffer offset:0 atIndex:4];
      }
      else {
        [encoder setBytes:&params length:sizeof(params) atIndex:4];
      }
      /* Enhance Details' detail directions (read in its mode only). */
      size_t details_offset = 0;
      id<MTLBuffer> details_buffer = extra.detail_directions.size() == positions.size() ?
                                         wrap(s, extra.detail_directions, details_offset) :
                                         positions_buffer;
      if (details_buffer == nil) {
        [encoder endEncoding];
        return false;
      }
      [encoder setBuffer:details_buffer offset:details_offset atIndex:19];
      [encoder setComputePipelineState:pipeline];
      [encoder dispatchThreadgroups:groups
              threadsPerThreadgroup:MTLSizeMake(group_threads(pipeline), 1, 1)];
    }
    else if (pass == Pass::Mask) {
      [encoder setBytes:&params length:sizeof(params) atIndex:4];
      [encoder setComputePipelineState:s.mask_pipeline];
      [encoder dispatchThreadgroups:groups
              threadsPerThreadgroup:MTLSizeMake(group_threads(s.mask_pipeline), 1, 1)];
    }
    else if (ELEM(pass, Pass::OrigOffset, Pass::Layer, Pass::Pose)) {
      Array<bool> has_orig(task_nodes.size());
      if (!ensure_orig(s, object, nodes, task_nodes, has_orig) ||
          has_orig.as_span().contains(false))
      {
        [encoder endEncoding];
        return false;
      }
      id<MTLComputePipelineState> pipeline = pass == Pass::Layer ? s.layer_pipeline :
                                             pass == Pass::Pose  ? s.pose_pipeline :
                                                                   s.orig_offset_pipeline;
      if (pass == Pass::Pose) {
        /* The segments' matrices, and each segment's weights (unused slots: the first's). */
        const int segments = params.pose_segments;
        if (pipeline == nil || segments < 1 || segments > POSE_GPU_MAX_SEGMENTS ||
            extra.pose_weights.size() != segments ||
            extra.pose_matrices.size() != size_t(segments) * 8 * 48)
        {
          [encoder endEncoding];
          return false;
        }
        id<MTLBuffer> matrices_buffer = pool_upload(
            s, 8, extra.pose_matrices.data(), extra.pose_matrices.size_in_bytes());
        if (matrices_buffer == nil) {
          [encoder endEncoding];
          return false;
        }
        [encoder setBuffer:matrices_buffer offset:0 atIndex:21];
        for (int k = 0; k < POSE_GPU_MAX_SEGMENTS; k++) {
          const Span<float> weights = extra.pose_weights[std::min(k, segments - 1)];
          size_t weights_offset = 0;
          id<MTLBuffer> weights_buffer = weights.size() == positions.size() ?
                                             wrap(s, weights, weights_offset) :
                                             nil;
          if (weights_buffer == nil) {
            [encoder endEncoding];
            return false;
          }
          [encoder setBuffer:weights_buffer offset:weights_offset atIndex:22 + k];
        }
      }
      if (pass == Pass::Layer) {
        size_t displacement_offset = 0;
        id<MTLBuffer> displacement_buffer = displacement.size() == positions.size() ?
                                                wrap(s, displacement.as_span(),
                                                     displacement_offset) :
                                                nil;
        if (displacement_buffer == nil) {
          [encoder endEncoding];
          return false;
        }
        [encoder setBuffer:displacement_buffer offset:displacement_offset atIndex:11];
        /* The persistent base (else unread). */
        size_t base_positions_offset = positions_offset, base_normals_offset = positions_offset;
        id<MTLBuffer> base_positions_buffer = positions_buffer;
        id<MTLBuffer> base_normals_buffer = positions_buffer;
        if (params.layer_persistent != 0) {
          base_positions_buffer = extra.base_positions.size() == positions.size() ?
                                      wrap(s, extra.base_positions, base_positions_offset) :
                                      nil;
          base_normals_buffer = extra.base_normals.size() == positions.size() ?
                                    wrap(s, extra.base_normals, base_normals_offset) :
                                    nil;
        }
        if (base_positions_buffer == nil || base_normals_buffer == nil) {
          [encoder endEncoding];
          return false;
        }
        [encoder setBuffer:base_positions_buffer offset:base_positions_offset atIndex:19];
        [encoder setBuffer:base_normals_buffer offset:base_normals_offset atIndex:20];
      }
      [encoder setBytes:&params length:sizeof(params) atIndex:4];
      [encoder setBuffer:s.orig_positions offset:0 atIndex:9];
      [encoder setBuffer:s.orig_normals offset:0 atIndex:10];
      [encoder setComputePipelineState:pipeline];
      [encoder dispatchThreadgroups:groups
              threadsPerThreadgroup:MTLSizeMake(group_threads(pipeline), 1, 1)];
    }
    else {
      const OffsetIndices<int> faces = mesh.faces();
      const Span<int> corner_verts = mesh.corner_verts();
      const GroupedSpan<int> vert_to_face = mesh.vert_to_face_map();
      size_t faces_offset = 0, corners_offset = 0, map_offsets_offset = 0, map_offset = 0,
             hide_poly_offset = 0;
      id<MTLBuffer> faces_buffer = wrap(s, faces.data(), faces_offset);
      id<MTLBuffer> corners_buffer = wrap(s, corner_verts, corners_offset);
      id<MTLBuffer> map_offsets_buffer = wrap(s, vert_to_face.offsets.data(), map_offsets_offset);
      id<MTLBuffer> map_buffer = vert_to_face.data.is_empty() ?
                                     positions_buffer :
                                     wrap(s, vert_to_face.data, map_offset);
      id<MTLBuffer> hide_poly_buffer = use_hide_poly ?
                                           wrap(s, Span<bool>(attribute_data.hide_poly),
                                                hide_poly_offset) :
                                           positions_buffer;
      const size_t scratch_size = std::max<size_t>(positions.size_in_bytes(), 16);
      if (s.scratch == nil || s.scratch.length < scratch_size) {
        s.scratch = nil;
        s.scratch = [s.device newBufferWithLength:scratch_size
                                          options:MTLResourceStorageModePrivate];
      }
      if (faces_buffer == nil || corners_buffer == nil || map_offsets_buffer == nil ||
          map_buffer == nil || hide_poly_buffer == nil || s.scratch == nil)
      {
        [encoder endEncoding];
        return false;
      }
      [encoder setBuffer:s.scratch offset:0 atIndex:6];
      [encoder setBuffer:faces_buffer offset:faces_offset atIndex:9];
      [encoder setBuffer:corners_buffer offset:corners_offset atIndex:10];
      [encoder setBuffer:map_offsets_buffer offset:map_offsets_offset atIndex:11];
      [encoder setBuffer:map_buffer offset:map_offset atIndex:12];
      [encoder setBuffer:hide_poly_buffer offset:hide_poly_offset atIndex:13];
      /* Not read unless boundary vertices are left to the CPU (bound there). */
      [encoder setBuffer:positions_buffer offset:positions_offset atIndex:16];
      const MTLSize smooth_threads = MTLSizeMake(group_threads(s.smooth_pipeline), 1, 1);
      const MTLSize apply_threads = MTLSizeMake(group_threads(s.apply_pipeline), 1, 1);
      if (pass == Pass::SmoothMask) {
        /* Per iteration (each, as on the CPU, also one of strength 0): every average from the masks
         * before it, then applied (a serial encoder: each dispatch sees the last one's writes). */
        if (s.smooth_mask_average_pipeline == nil || s.smooth_mask_apply_pipeline == nil ||
            params.tex.enabled != 0)
        {
          [encoder endEncoding];
          return false;
        }
        for (const float strength : strengths) {
          params.strength = strength;
          [encoder setBytes:&params length:sizeof(params) atIndex:4];
          [encoder setComputePipelineState:s.smooth_mask_average_pipeline];
          [encoder dispatchThreadgroups:groups
                  threadsPerThreadgroup:MTLSizeMake(
                                            group_threads(s.smooth_mask_average_pipeline), 1, 1)];
          [encoder setComputePipelineState:s.smooth_mask_apply_pipeline];
          [encoder dispatchThreadgroups:groups
                  threadsPerThreadgroup:MTLSizeMake(group_threads(s.smooth_mask_apply_pipeline),
                                                    1,
                                                    1)];
        }
      }
      if (pass == Pass::Slide) {
        /* All moves from the positions before the dab (the CPU reads neighbors other threads are
         * moving: stock Blender's race), then applied. */
        Array<bool> has_orig(task_nodes.size());
        if (!ensure_orig(s, object, nodes, task_nodes, has_orig) ||
            has_orig.as_span().contains(false))
        {
          [encoder endEncoding];
          return false;
        }
        [encoder setBytes:&params length:sizeof(params) atIndex:4];
        [encoder setBuffer:s.orig_positions offset:0 atIndex:14];
        [encoder setBuffer:s.orig_normals offset:0 atIndex:15];
        [encoder setComputePipelineState:s.slide_pipeline];
        [encoder dispatchThreadgroups:groups
                threadsPerThreadgroup:MTLSizeMake(group_threads(s.slide_pipeline), 1, 1)];
        [encoder setComputePipelineState:s.apply_pipeline];
        [encoder dispatchThreadgroups:groups threadsPerThreadgroup:apply_threads];
      }
      if (pass == Pass::SurfaceSmooth) {
        /* The factors once (from the positions before the dab), then per iteration: the
         * Laplacian displacements and moves (all from the positions before it), applied; the
         * displacement moves, applied. */
        Array<bool> has_orig(task_nodes.size());
        if (!ensure_orig(s, object, nodes, task_nodes, has_orig) ||
            has_orig.as_span().contains(false))
        {
          [encoder endEncoding];
          return false;
        }
        size_t laplacian_offset = 0;
        id<MTLBuffer> laplacian_buffer = extra.laplacian.size() == positions.size() ?
                                             wrap(s, extra.laplacian.as_span(), laplacian_offset) :
                                             nil;
        const size_t factors_size = std::max<size_t>(positions.size() * sizeof(float), 16);
        if (s.factors == nil || s.factors.length < factors_size) {
          s.factors = nil;
          s.factors = [s.device newBufferWithLength:factors_size
                                            options:MTLResourceStorageModePrivate];
        }
        if (laplacian_buffer == nil || s.factors == nil) {
          [encoder endEncoding];
          return false;
        }
        [encoder setBytes:&params length:sizeof(params) atIndex:4];
        [encoder setBuffer:s.orig_positions offset:0 atIndex:14];
        [encoder setBuffer:laplacian_buffer offset:laplacian_offset atIndex:19];
        [encoder setBuffer:s.factors offset:0 atIndex:21];
        auto dispatch = [&](id<MTLComputePipelineState> pipeline) {
          [encoder setComputePipelineState:pipeline];
          [encoder dispatchThreadgroups:groups
                  threadsPerThreadgroup:MTLSizeMake(group_threads(pipeline), 1, 1)];
        };
        dispatch(s.surface_smooth_factors_pipeline);
        for (int iteration = 0; iteration < extra.iterations; iteration++) {
          dispatch(s.surface_smooth_laplacian_pipeline);
          dispatch(s.apply_pipeline);
          dispatch(s.surface_smooth_displace_pipeline);
          dispatch(s.apply_pipeline);
        }
      }
      if (pass == Pass::Relax) {
        /* Each iteration's moves from the positions before it (as the CPU: all computed, then
         * applied), then applied. With mesh boundary vertices: per iteration, the CPU's moves of
         * those, the GPU's (which leaves them), then the CPU's applied; one command buffer per
         * iteration, the bounds after all. */
        Array<bool> has_orig(task_nodes.size());
        if (!ensure_orig(s, object, nodes, task_nodes, has_orig) ||
            has_orig.as_span().contains(false))
        {
          [encoder endEncoding];
          return false;
        }
        const BitVector<> &boundary = ss.boundary_info_cache->verts;
        size_t bits_offset = 0;
        id<MTLBuffer> bits_buffer = boundary.is_empty() ?
                                        positions_buffer :
                                        wrap(s,
                                             boundary.data(),
                                             size_t((boundary.size() + 63) / 64) * 8,
                                             bits_offset);
        if (bits_buffer == nil) {
          [encoder endEncoding];
          return false;
        }
        params.skip_boundary = boundary_verts.is_empty() ? 0 : 1;
        const MTLSize relax_threads = MTLSizeMake(group_threads(s.relax_pipeline), 1, 1);
        auto bind = [&](id<MTLComputeCommandEncoder> e) {
          [e setBuffer:positions_buffer offset:positions_offset atIndex:0];
          [e setBuffer:normals_buffer offset:normals_offset atIndex:1];
          [e setBuffer:mask_buffer offset:mask_offset atIndex:2];
          [e setBuffer:task_buffer offset:0 atIndex:3];
          [e setBytes:&params length:sizeof(params) atIndex:4];
          [e setBytes:lut length:sizeof(lut) atIndex:5];
          [e setBuffer:s.scratch offset:0 atIndex:6];
          [e setBuffer:s.node_verts offset:0 atIndex:7];
          [e setBuffer:hide_vert_buffer offset:hide_vert_offset atIndex:8];
          [e setBuffer:faces_buffer offset:faces_offset atIndex:9];
          [e setBuffer:corners_buffer offset:corners_offset atIndex:10];
          [e setBuffer:map_offsets_buffer offset:map_offsets_offset atIndex:11];
          [e setBuffer:map_buffer offset:map_offset atIndex:12];
          [e setBuffer:hide_poly_buffer offset:hide_poly_offset atIndex:13];
          [e setBuffer:s.orig_positions offset:0 atIndex:14];
          [e setBuffer:s.orig_normals offset:0 atIndex:15];
          [e setBuffer:bits_buffer offset:bits_offset atIndex:16];
          [e setBuffer:automask_buffer offset:automask_offset atIndex:17];
          [e setBuffer:texture_buffer offset:texture_offset atIndex:18];
        };
        if (boundary_verts.is_empty()) {
          bind(encoder);
          for (int iteration = 0; iteration < extra.iterations; iteration++) {
            [encoder setComputePipelineState:s.relax_pipeline];
            [encoder dispatchThreadgroups:groups threadsPerThreadgroup:relax_threads];
            [encoder setComputePipelineState:s.apply_pipeline];
            [encoder dispatchThreadgroups:groups threadsPerThreadgroup:apply_threads];
          }
        }
        else {
          [encoder endEncoding];
          const float strength = params.strength;
          Array<float> boundary_factors = boundary_relax_factors(depsgraph,
                                                                 object,
                                                                 brush,
                                                                 attribute_data,
                                                                 nodes,
                                                                 task_nodes,
                                                                 s.node_boundary,
                                                                 strength,
                                                                 automask_values);
          Array<float3> boundary_moves(boundary_verts.size());
          for (int iteration = 0; iteration < extra.iterations; iteration++) {
            smooth::calc_relaxed_translations_faces(positions,
                                                    normals,
                                                    faces,
                                                    corner_verts,
                                                    vert_to_face,
                                                    ss.boundary_info_cache->verts,
                                                    ss.boundary_info_cache->edges,
                                                    attribute_data.face_sets,
                                                    attribute_data.hide_poly,
                                                    false,
                                                    boundary_verts,
                                                    boundary_factors,
                                                    boundary_moves);
            id<MTLCommandBuffer> step_buffer = [s.queue commandBuffer];
            id<MTLComputeCommandEncoder> step = [step_buffer computeCommandEncoder];
            bind(step);
            [step setComputePipelineState:s.relax_pipeline];
            [step dispatchThreadgroups:groups threadsPerThreadgroup:relax_threads];
            [step setComputePipelineState:s.apply_pipeline];
            [step dispatchThreadgroups:groups threadsPerThreadgroup:apply_threads];
            [step endEncoding];
            {
              bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
              commit_and_wait(step_buffer);
            }
            if (step_buffer.error != nil) {
              return false;
            }
            for (const int64_t k : boundary_verts.index_range()) {
              positions[boundary_verts[k]] += boundary_moves[k];
            }
          }
          /* A new command buffer for the bounds below. */
          command_buffer = [s.queue commandBuffer];
          encoder = [command_buffer computeCommandEncoder];
          [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
          [encoder setBuffer:task_buffer offset:0 atIndex:3];
          [encoder setBuffer:s.node_verts offset:0 atIndex:7];
        }
      }
      /* Smooth: each iteration reads the positions from before it (a serial encoder: each
       * dispatch sees the last one's writes). */
      if (pass == Pass::Smooth && boundary_verts.is_empty()) {
        for (const float strength : strengths) {
          if (strength == 0.0f) {
            /* All factors 0: nothing moves (as on the CPU). */
            continue;
          }
          params.strength = strength;
          [encoder setBytes:&params length:sizeof(params) atIndex:4];
          [encoder setComputePipelineState:s.smooth_pipeline];
          [encoder dispatchThreadgroups:groups threadsPerThreadgroup:smooth_threads];
          [encoder setComputePipelineState:s.apply_pipeline];
          [encoder dispatchThreadgroups:groups threadsPerThreadgroup:apply_threads];
        }
      }
      else if (pass == Pass::Smooth) {
        /* With mesh boundary vertices: per iteration, the CPU's moves of those (from the positions
         * before the iteration), the GPU's iteration (which leaves them), then the CPU's moves
         * applied. One command buffer per iteration; the bounds after all. */
        const BitVector<> &boundary = ss.boundary_info_cache->verts;
        size_t bits_offset = 0;
        id<MTLBuffer> bits_buffer = wrap(
            s, boundary.data(), size_t((boundary.size() + 63) / 64) * 8, bits_offset);
        [encoder endEncoding];
        if (bits_buffer == nil) {
          return false;
        }
        params.skip_boundary = 1;
        const Span<float3> cpu_normals = (brush.flag & BRUSH_FRONTFACE) ?
                                             bke::pbvh::vert_normals_eval(depsgraph, object) :
                                             Span<float3>();
        Array<float3> boundary_moves(boundary_verts.size());
        int64_t verify_bits = 0, verify_gpu_moved = 0;
        if (g_switches.verify) {
          for (const int i : task_nodes) {
            for (const int vert : nodes[i].verts()) {
              verify_bits += boundary[vert] ? 1 : 0;
            }
          }
        }
        Array<float3> verify_before;
        for (const float strength : strengths) {
          if (strength == 0.0f) {
            continue;
          }
          boundary_smooth_moves(ss,
                                brush,
                                positions,
                                cpu_normals,
                                attribute_data,
                                faces,
                                corner_verts,
                                vert_to_face,
                                *ss.boundary_info_cache,
                                boundary_verts,
                                strength,
                                automask_values,
                                boundary_moves);
          params.strength = strength;
          if (g_switches.verify) {
            verify_before.reinitialize(boundary_verts.size());
            for (const int64_t k : boundary_verts.index_range()) {
              verify_before[k] = positions[boundary_verts[k]];
            }
          }
          id<MTLCommandBuffer> step_buffer = [s.queue commandBuffer];
          id<MTLComputeCommandEncoder> step = [step_buffer computeCommandEncoder];
          [step setBuffer:positions_buffer offset:positions_offset atIndex:0];
          [step setBuffer:normals_buffer offset:normals_offset atIndex:1];
          [step setBuffer:mask_buffer offset:mask_offset atIndex:2];
          [step setBuffer:task_buffer offset:0 atIndex:3];
          [step setBytes:&params length:sizeof(params) atIndex:4];
          [step setBytes:lut length:sizeof(lut) atIndex:5];
          [step setBuffer:s.scratch offset:0 atIndex:6];
          [step setBuffer:s.node_verts offset:0 atIndex:7];
          [step setBuffer:hide_vert_buffer offset:hide_vert_offset atIndex:8];
          [step setBuffer:faces_buffer offset:faces_offset atIndex:9];
          [step setBuffer:corners_buffer offset:corners_offset atIndex:10];
          [step setBuffer:map_offsets_buffer offset:map_offsets_offset atIndex:11];
          [step setBuffer:map_buffer offset:map_offset atIndex:12];
          [step setBuffer:hide_poly_buffer offset:hide_poly_offset atIndex:13];
          [step setBuffer:bits_buffer offset:bits_offset atIndex:16];
          [step setBuffer:automask_buffer offset:automask_offset atIndex:17];
          [step setBuffer:texture_buffer offset:texture_offset atIndex:18];
          [step setComputePipelineState:s.smooth_pipeline];
          [step dispatchThreadgroups:groups threadsPerThreadgroup:smooth_threads];
          [step setComputePipelineState:s.apply_pipeline];
          [step dispatchThreadgroups:groups threadsPerThreadgroup:apply_threads];
          [step endEncoding];
          {
            bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
            commit_and_wait(step_buffer);
          }
          if (step_buffer.error != nil) {
            return false;
          }
          if (g_switches.verify) {
            for (const int64_t k : boundary_verts.index_range()) {
              verify_gpu_moved += math::distance_squared(positions[boundary_verts[k]],
                                                         verify_before[k]) > 0.0f ?
                                      1 :
                                      0;
            }
          }
          for (const int64_t k : boundary_verts.index_range()) {
            positions[boundary_verts[k]] += boundary_moves[k];
          }
        }
        if (g_switches.verify) {
          char line[256];
          SNPRINTF(line,
                   "mesh smooth boundary: %d nodes, %lld boundary verts in the dab, %lld "
                   "collected, %lld moved by the GPU (should be 0)",
                   int(task_nodes.size()),
                   (long long)verify_bits,
                   (long long)boundary_verts.size(),
                   (long long)verify_gpu_moved);
          bke::pbvh::sculpt_debug_log(line);
        }
        /* A new command buffer for the bounds below. */
        command_buffer = [s.queue commandBuffer];
        encoder = [command_buffer computeCommandEncoder];
        [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
        [encoder setBuffer:task_buffer offset:0 atIndex:3];
        [encoder setBuffer:s.node_verts offset:0 atIndex:7];
      }
    }

    /* The nodes' bounds (the Mask brush: their mask flags, in the same buffer). */
    id<MTLComputePipelineState> finish_pipeline = ELEM(pass, Pass::Mask, Pass::SmoothMask) ?
                                                      s.mask_flags_pipeline :
                                                      s.bounds_pipeline;
    [encoder setBuffer:bounds_buffer offset:0 atIndex:6];
    [encoder setComputePipelineState:finish_pipeline];
    [encoder dispatchThreadgroups:groups
            threadsPerThreadgroup:MTLSizeMake(group_threads(finish_pipeline), 1, 1)];
    [encoder endEncoding];
    marks[6] = CACurrentMediaTime();
    if (queue) {
      /* Returned before the GPU is done: it lands when the queue drains (#queue_land). */
      [command_buffer commit];
      marks[7] = CACurrentMediaTime();
      static bool hooks_set = false;
      if (!hooks_set) {
        bke::pbvh::set_gpu_work_wait_mesh(queue_wait_hook);
        bke::pbvh::set_gpu_ray_wait(queue_ray_hook);
        hooks_set = true;
      }
      const uint64_t seq = ++s.queue_seq;
      for (const int i : task_nodes) {
        s.node_written[i] = seq;
      }
      for (const int i : fresh.seen) {
        s.node_seen[i].set();
      }
      for (const int i : fresh.fix_nodes) {
        s.node_fix[i] = seq;
      }
      /* SHARiT (F3): a frame drawn while it runs (the frame doesn't wait for the queue) still
       * covers it: its nodes' boxes now (with the normals' margin), widened by how far the dab
       * can move a vertex. The queued brushes (Draw, Inflate, Draw Sharp, Crease, Blob) move one
       * at most radius x strength along a normal; Crease and Blob's pinch pulls toward the dab's
       * center, inside its nodes. Its nodes' exact boxes come again when it lands
       * (#finish_dab). */
      {
        Bounds<float3> reach(float3(1.0f), float3(-1.0f));
        for (const int i : task_nodes) {
          const Bounds<float3> b = bke::sharit_damage::moved_box_mesh(
              nodes[i].bounds_, nodes[i].bounds_, nodes[i].all_verts().size());
          if (bke::sharit_damage::is_valid(b)) {
            reach = bke::sharit_damage::is_valid(reach) ? bounds::merge(reach, b) : b;
          }
        }
        if (bke::sharit_damage::is_valid(reach)) {
          const float pad = 1.25f * ss.cache->radius * std::abs(ss.cache->bstrength);
          bke::sharit_damage::add(
              object, Bounds<float3>{reach.min - float3(pad), reach.max + float3(pad)});
        }
      }
      Shared::QueuedDab dab;
      dab.command_buffer = command_buffer;
      dab.seq = seq;
      dab.task_nodes = std::move(task_nodes);
      dab.tasks = task_buffer;
      dab.results = bounds_buffer;
      dab.fix_verts = fix_verts_buffer;
      dab.fix_out = fix_out_buffer;
      dab.fix_targets = std::move(fresh.fix_targets);
      dab.commit_time = marks[7];
      s.queue_pbvh = &pbvh;
      s.queue_object = &object;
      s.queue_positions = positions.data();
      s.queue_positions_num = positions.size();
      s.queued.append(std::move(dab));
      s.queue_stats[0]++;
      if (bke::sculpt_timing::enabled()) {
        bke::sculpt_timing::g_totals.gpu_queued++;
      }
      call_end.settle = false;
      /* What is done lands now (no wait), so fewer undo fix-ups and ray waits depend on it. */
      queue_land_completed(s);
      if (s.queued.size() > QUEUE_DEPTH) {
        s.queue_stats[2]++;
        queue_land(s, s.queued.size() - QUEUE_DEPTH);
      }
      if (g_switches.log) {
        /* Development: the call's CPU parts (ms): checks and the stroke's note; the mesh's arrays
         * and attributes; the lock and the task list; wrapped buffers; parameters, the queue's
         * new nodes and its buffers; encoding; the commit; the depth wait. */
        char line[256];
        SNPRINTF(line,
                 "dense queued prep: %d nodes %lld verts: checks %.3f arrays %.3f tasks %.3f wraps "
                 "%.3f params %.3f encode %.3f commit %.3f depth_wait %.3f total %.3f",
                 int(s.queued.last().task_nodes.size()),
                 (long long)verts_num,
                 (marks[1] - marks[0]) * 1e3,
                 (marks[2] - marks[1]) * 1e3,
                 (marks[3] - marks[2]) * 1e3,
                 (marks[4] - marks[3]) * 1e3,
                 (marks[5] - marks[4]) * 1e3,
                 (marks[6] - marks[5]) * 1e3,
                 (marks[7] - marks[6]) * 1e3,
                 (CACurrentMediaTime() - marks[7]) * 1e3,
                 (CACurrentMediaTime() - marks[0]) * 1e3);
        bke::pbvh::sculpt_debug_log(line);
      }
      return true;
    }
    if (s.deferred && extra.fused == nullptr) {
      /* Returned before the GPU is done: #wait_pending finishes it (the next call into this
       * module, or #mesh_gpu_wait). The positions and the nodes' bounds aren't current until
       * then. */
      [command_buffer commit];
      s.pending.command_buffer = command_buffer;
      s.pending.mask = ELEM(pass, Pass::Mask, Pass::SmoothMask);
      s.pending.pbvh = &pbvh;
      s.pending.object = &object;
      s.pending.task_nodes = std::move(task_nodes);
      s.pending.results = bounds_buffer;
      return true;
    }
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
    if (extra.fused) {
      const float *r = static_cast<const float *>(fused_result_buffer.contents);
      MeshFusedResult &result = *extra.fused->result;
      result.area_no = float3(r[0], r[1], r[2]);
      result.valid = r[3] != 0.0f;
      result.area_co = float3(r[4], r[5], r[6]);
      s.fused_stats[0]++;
      s.fused_stats[1] += result.valid ? 0 : 1;
      if (g_switches.verify) {
        char line[200];
        SNPRINTF(line,
                 "dense fused verify: kind %d, %d sample nodes, %d brush nodes, normal diff %.2e, "
                 "center diff %.2e (of radius), plane %d",
                 int(extra.fused->kind),
                 int(sample_tasks.size()),
                 int(task_nodes.size()),
                 math::reduce_max(math::abs(result.area_no - verify_no)),
                 math::reduce_max(math::abs(result.area_co - verify_co)) / cache.radius,
                 result.valid ? 1 : 0);
        bke::pbvh::sculpt_debug_log(line);
      }
      if (extra.fused->before_bounds) {
        extra.fused->before_bounds(result);
      }
    }
    finish_dab(ELEM(pass, Pass::Mask, Pass::SmoothMask), nodes, task_nodes, bounds_buffer, &object);
  }
  return true;
}

/** Normals of fewer faces than this stay on the CPU. */
constexpr int64_t GPU_MIN_NORMAL_FACES = 100000;

/** #bke::pbvh::mesh_gpu_normals. */
bool mesh_normals(const Object &object,
                  const Span<float3> positions,
                  const OffsetIndices<int> faces,
                  const Span<int> corner_verts,
                  const GroupedSpan<int> vert_to_face_map,
                  const Span<bke::pbvh::MeshNode> nodes,
                  const IndexMask &nodes_to_update,
                  MutableSpan<float3> face_normals,
                  MutableSpan<float3> vert_normals)
{
  /* During strokes and mesh filters, and outside them (SHARiT section A: undo, redo and anything
   * else that tags positions in Sculpt Mode). Outside a stroke or filter every call reads the
   * switches (#begin_owner with its own owner). */
  const SculptSession *ss = object.runtime->sculpt_session;
  if (ss == nullptr) {
    return false;
  }
  static const char outside_owner = 0;
  const void *owner = ss->cache        ? static_cast<const void *>(ss->cache) :
                      ss->filter_cache ? static_cast<const void *>(ss->filter_cache) :
                                         static_cast<const void *>(&outside_owner);
  const bool first_step = ss->cache ? stroke_is_first_brush_step(*ss->cache) :
                                      ss->filter_cache == nullptr;
  {
    /* As #note_stroke: any deferred or queued dab finished first. */
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    wait_pending(s);
    queue_drain_all(s);
    s.call_start = CACurrentMediaTime();
    begin_owner(s, owner, first_step);
  }
  if (nodes_to_update.is_empty() || g_switches.off || g_switches.no_normals) {
    return false;
  }
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    /* (-=S=- 12-09: until the kernels are taken up #shared_ensure declines and the CPU makes
     * the normals. This call used to compile them, on the main thread: seconds, at the mirror's
     * first switch and at the first stroke after an install.) */
    if (!shared_ensure(s) || !begin_owner(s, owner, false) ||
        !ensure_node_verts(s, nodes, nodes_to_update) ||
        !ensure_node_faces(s, nodes, nodes_to_update))
    {
      return false;
    }
    Vector<Task> face_tasks;
    Vector<Task> vert_tasks;
    int64_t faces_num = 0;
    nodes_to_update.foreach_index([&](const int i) {
      const int64_t node_faces = s.node_faces_first[i + 1] - s.node_faces_first[i];
      if (node_faces > 0) {
        face_tasks.append({uint32_t(s.node_faces_first[i]), uint32_t(node_faces), 0, 0});
        faces_num += node_faces;
      }
      const int64_t total = s.node_first[i + 1] - s.node_first[i];
      if (total > 0) {
        vert_tasks.append({uint32_t(s.node_first[i]), uint32_t(s.node_unique[i]), uint32_t(total), 0});
      }
    });
    if (face_tasks.is_empty() || vert_tasks.is_empty() ||
        !dab_big_enough(faces_num, GPU_MIN_NORMAL_FACES))
    {
      return false;
    }
    bke::sculpt_timing::Scope timing(bke::sculpt_timing::NormalsGpu);
    size_t positions_offset = 0, face_normals_offset = 0, vert_normals_offset = 0,
           faces_offset = 0, corners_offset = 0, map_offsets_offset = 0, map_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(s, positions, positions_offset);
    id<MTLBuffer> face_normals_buffer = wrap(s, face_normals.as_span(), face_normals_offset);
    id<MTLBuffer> vert_normals_buffer = wrap(s, vert_normals.as_span(), vert_normals_offset);
    id<MTLBuffer> faces_buffer = wrap(s, faces.data(), faces_offset);
    id<MTLBuffer> corners_buffer = wrap(s, corner_verts, corners_offset);
    id<MTLBuffer> map_offsets_buffer = wrap(s, vert_to_face_map.offsets.data(), map_offsets_offset);
    id<MTLBuffer> map_buffer = wrap(s, vert_to_face_map.data, map_offset);
    id<MTLBuffer> face_task_buffer = pool_upload(
        s, 2, face_tasks.data(), face_tasks.size() * sizeof(Task));
    id<MTLBuffer> vert_task_buffer = pool_upload(
        s, 3, vert_tasks.data(), vert_tasks.size() * sizeof(Task));
    if (positions_buffer == nil || face_normals_buffer == nil || vert_normals_buffer == nil ||
        faces_buffer == nil || corners_buffer == nil || map_offsets_buffer == nil ||
        map_buffer == nil || face_task_buffer == nil || vert_task_buffer == nil)
    {
      return false;
    }
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    /* The face normals, then (a serial encoder) the vertex normals from them. */
    [encoder setComputePipelineState:s.face_normals_pipeline];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:face_task_buffer offset:0 atIndex:3];
    [encoder setBuffer:face_normals_buffer offset:face_normals_offset atIndex:6];
    [encoder setBuffer:s.node_faces offset:0 atIndex:7];
    [encoder setBuffer:faces_buffer offset:faces_offset atIndex:9];
    [encoder setBuffer:corners_buffer offset:corners_offset atIndex:10];
    [encoder dispatchThreadgroups:MTLSizeMake(face_tasks.size(), 1, 1)
            threadsPerThreadgroup:MTLSizeMake(group_threads(s.face_normals_pipeline), 1, 1)];
    [encoder setComputePipelineState:s.vert_normals_pipeline];
    [encoder setBuffer:face_normals_buffer offset:face_normals_offset atIndex:1];
    [encoder setBuffer:vert_task_buffer offset:0 atIndex:3];
    [encoder setBuffer:vert_normals_buffer offset:vert_normals_offset atIndex:6];
    [encoder setBuffer:s.node_verts offset:0 atIndex:7];
    [encoder setBuffer:map_offsets_buffer offset:map_offsets_offset atIndex:11];
    [encoder setBuffer:map_buffer offset:map_offset atIndex:12];
    [encoder dispatchThreadgroups:MTLSizeMake(vert_tasks.size(), 1, 1)
            threadsPerThreadgroup:MTLSizeMake(group_threads(s.vert_normals_pipeline), 1, 1)];
    [encoder endEncoding];
    commit_and_wait(command_buffer, bke::sculpt_timing::NormalsFull);
    if (command_buffer.error != nil) {
      return false;
    }
    if (g_switches.verify) {
      /* Self-check: the CPU's normals of the same faces and vertices. */
      float face_diff = 0.0f, vert_diff = 0.0f;
      int64_t verts_checked = 0;
      nodes_to_update.foreach_index([&](const int i) {
        for (const int face : nodes[i].faces()) {
          const float3 normal = bke::mesh::face_normal_calc(positions,
                                                            corner_verts.slice(faces[face]));
          face_diff = std::max(face_diff, math::reduce_max(math::abs(normal - face_normals[face])));
        }
        for (const int vert : nodes[i].all_verts()) {
          float3 sum(0.0f);
          for (const int face : vert_to_face_map[vert]) {
            sum += face_normals[face];
          }
          float length;
          float3 normal = math::normalize_and_get_length(sum, length);
          if (length == 0.0f) {
            normal = float3(0, 0, 1);
          }
          vert_diff = std::max(vert_diff, math::reduce_max(math::abs(normal - vert_normals[vert])));
          verts_checked++;
        }
      });
      char line[256];
      SNPRINTF(line,
               "mesh gpu normals: %lld faces max diff %.2e, %lld verts max diff %.2e",
               (long long)faces_num,
               face_diff,
               (long long)verts_checked,
               vert_diff);
      bke::pbvh::sculpt_debug_log(line);
    }
    return true;
  }
}

/** The hook set when the app starts. */
struct RegisterMeshNormals {
  RegisterMeshNormals()
  {
    bke::pbvh::mesh_gpu_normals = mesh_normals;
    /* -=S=- (12-09): the kernels are compiled on their own thread a moment after the app's
     * first frame, long before anything needs them. */
    kernels_compile_when_app_draws(kernels_compile_begin, 1.0);
  }
} register_mesh_normals;

}  // namespace

void mesh_gpu_wait()
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  wait_pending(s);
}

void mesh_filter_batch(const bool batch)
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  if (!batch) {
    wait_pending(s);
  }
  s.filter_batch = batch;
}

void mesh_set_deferred(const bool deferred)
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  wait_pending(s);
  s.deferred = deferred;
}

void mesh_queue_drain(const bool /*positions_will_change*/)
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  queue_drain_all(s);
  if (g_switches.verify && s.queue_stats[0] > 0 && s.queue_pbvh != nullptr &&
      s.queue_positions != nullptr)
  {
    /* Self-check after a stroke with queued dabs: every node's bounds. Leaves the queue moved:
     * from the positions; parents: their children's merged. */
    const Span<bke::pbvh::MeshNode> nodes = s.queue_pbvh->nodes<bke::pbvh::MeshNode>();
    int64_t checked = 0, wrong = 0;
    for (const int i : nodes.index_range()) {
      const bke::pbvh::MeshNode &node = nodes[i];
      Bounds<float3> expected;
      if (node.flag_ & bke::pbvh::Node::Leaf) {
        if (i >= s.node_written.size() || s.node_written[i] == 0 || node.all_verts().is_empty()) {
          continue;
        }
        expected = Bounds<float3>(float3(FLT_MAX), float3(-FLT_MAX));
        for (const int vert : node.all_verts()) {
          math::min_max(s.queue_positions[vert], expected.min, expected.max);
        }
      }
      else {
        expected = bounds::merge(nodes[node.children_offset_].bounds_,
                                 nodes[node.children_offset_ + 1].bounds_);
      }
      checked++;
      wrong += (expected.min != node.bounds_.min || expected.max != node.bounds_.max) ? 1 : 0;
    }
    char line[160];
    SNPRINTF(line,
             "dense queue verify: bounds of %lld nodes checked, %lld stale (should be 0)",
             (long long)checked,
             (long long)wrong);
    bke::pbvh::sculpt_debug_log(line);
  }
  if (g_switches.log && s.queue_stats[0] > 0) {
    char line[160];
    SNPRINTF(line,
             "dense queue: %lld dabs queued, %lld drains, %lld depth waits, %lld ray waits",
             (long long)s.queue_stats[0],
             (long long)s.queue_stats[1],
             (long long)s.queue_stats[2],
             (long long)s.queue_stats[3]);
    bke::pbvh::sculpt_debug_log(line);
  }
  std::fill_n(s.queue_stats, 4, 0);
  if ((g_switches.log || g_switches.verify) && s.fused_stats[0] > 0) {
    char line[160];
    SNPRINTF(line,
             "dense fused: %lld dabs, %lld without a plane, %lld with nodes outside the expected",
             (long long)s.fused_stats[0],
             (long long)s.fused_stats[1],
             (long long)s.fused_stats[2]);
    bke::pbvh::sculpt_debug_log(line);
  }
  std::fill_n(s.fused_stats, 3, 0);
}

bool mesh_queue_pending()
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  return !s.queued.is_empty();
}

void mesh_stroke_begin()
{
  /* -=S=- (12-09): between strokes is where a module takes its compiled kernels up. */
  grids_kernels_stroke_begin();
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  s.stroke_begun = true;
  kernels_take_up(s);
  queue_drain_all(s);
  s.queue_new_stroke = true;
  s.fused_small_cache = nullptr;
  /* #begin_call then sees a new stroke, even at the last stroke cache's address. */
  s.wraps_stroke = nullptr;
}

void debug_limit_bench(const Object &object)
{
  /* `gpu_dense_limit_bench_` (development): at a multires stroke's start, the limit-surface
   * evaluation the multires displacement brushes do, timed, into `sculpt_verify.log`: per grid as
   * #BKE_subdiv_ccg_eval_limit_positions does it (positions and derivatives, one batch per grid:
   * OpenSubdiv's Metal evaluator from 16384 points), and positions only on the CPU
   * (#bke::subdiv::eval_limit_point per point, threaded), and how far the two differ. */
  if (!SHARIT_DEV_SWITCH("gpu_dense_limit_bench_")) {
    return;
  }
  const SculptSession *ss = object.runtime->sculpt_session;
  if (ss == nullptr || ss->subdiv_ccg == nullptr || ss->subdiv_ccg->subdiv == nullptr) {
    return;
  }
  const SubdivCCG &subdiv_ccg = *ss->subdiv_ccg;
  bke::subdiv::Subdiv *subdiv = subdiv_ccg.subdiv;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grids_num = subdiv_ccg.grids_num;
  const int measured = std::min(grids_num, 4);
  const Span<int> ptex_offsets = bke::subdiv::face_ptex_offset_get(subdiv);
  const OffsetIndices<int> faces = subdiv_ccg.faces;
  Array<float3> batched(key.grid_area);
  Array<float3> single(key.grid_area);
  double t_batched = 0.0, t_single = 0.0, t_points = 0.0;
  float max_diff = 0.0f;
  for (const int grid : IndexRange(measured)) {
    double t0 = BLI_time_now_seconds();
    BKE_subdiv_ccg_eval_limit_positions(subdiv_ccg, key, grid, batched);
    t_batched += BLI_time_now_seconds() - t0;
    /* The grid's points (as `subdiv_ccg_coord_to_ptex_coord`). */
    t0 = BLI_time_now_seconds();
    Array<bke::subdiv::PatchPoint> points(key.grid_area);
    const float grid_size_1_inv = 1.0f / (float(key.grid_size) - 1);
    const int face_index = BKE_subdiv_ccg_grid_to_face_index(subdiv_ccg, grid);
    const IndexRange face = faces[face_index];
    const float corner = grid - face.start();
    for (const int y : IndexRange(key.grid_size)) {
      for (const int x : IndexRange(key.grid_size)) {
        bke::subdiv::PatchPoint &point = points[CCG_grid_xy_to_index(key.grid_size, x, y)];
        const float grid_u = x * grid_size_1_inv;
        const float grid_v = y * grid_size_1_inv;
        point.ptex_face = ptex_offsets[face_index];
        if (face.size() == 4) {
          bke::subdiv::rotate_grid_to_quad(corner, grid_u, grid_v, &point.u, &point.v);
        }
        else {
          point.ptex_face += int(corner);
          point.u = 1.0f - grid_v;
          point.v = 1.0f - grid_u;
        }
      }
    }
    t_points += BLI_time_now_seconds() - t0;
    t0 = BLI_time_now_seconds();
    threading::parallel_for(points.index_range(), 1024, [&](const IndexRange range) {
      for (const int64_t i : range) {
        single[i] = bke::subdiv::eval_limit_point(
            subdiv, points[i].ptex_face, points[i].u, points[i].v);
      }
    });
    t_single += BLI_time_now_seconds() - t0;
    for (const int64_t i : batched.index_range()) {
      max_diff = std::max(max_diff, math::reduce_max(math::abs(batched[i] - single[i])));
    }
  }
  char line[320];
  SNPRINTF(line,
           "limit bench: %d grids of %d points (level grid size %d), measured %d: per grid "
           "%.2f ms as the brushes (positions + derivatives, batched), %.2f ms positions only "
           "on the CPU (+ %.2f ms making the points); max diff %.3g; limit caches %.1f MB",
           grids_num,
           key.grid_area,
           key.grid_size,
           measured,
           t_batched * 1000.0 / measured,
           t_single * 1000.0 / measured,
           t_points * 1000.0 / measured,
           max_diff,
           double(BKE_subdiv_ccg_limit_positions_memory()) / (1024.0 * 1024.0));
  bke::pbvh::sculpt_debug_log(line);
}

bool mesh_offset_brush(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float3 &offset,
                       const IndexMask &node_mask)
{
  return mesh_dab(
      depsgraph, sd, object, brush, node_mask, Pass::Offset, GPU_MIN_VERTS_LIGHT, offset, {}, false, {});
}

bool mesh_inflate_brush(const Depsgraph &depsgraph,
                        const Sculpt &sd,
                        Object &object,
                        const Brush &brush,
                        const float3 &scale,
                        const IndexMask &node_mask)
{
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Offset, GPU_MIN_VERTS_LIGHT,
                  scale,
                  {},
                  true,
                  [&](Params &params) { params.mode = 1; });
}

bool mesh_clay_brush(const Depsgraph &depsgraph,
                     const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const float4 &plane,
                     const float strength,
                     const IndexMask &node_mask)
{
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Offset, GPU_MIN_VERTS_CLAY,
                  float3(0.0f),
                  {},
                  false,
                  [&](Params &params) {
                    params.mode = 2;
                    for (int i = 0; i < 4; i++) {
                      params.plane[i] = plane[i];
                    }
                    params.strength = strength;
                  });
}

bool mesh_smooth_brush(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const Span<float> strengths,
                       const IndexMask &node_mask)
{
  return mesh_dab(
      depsgraph, sd, object, brush, node_mask, Pass::Smooth, GPU_MIN_VERTS_HEAVY, float3(0.0f), strengths, false, {});
}

bool mesh_clay_strips_brush(const Depsgraph &depsgraph,
                            const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            const float4x4 &mat,
                            const float3 &offset,
                            const IndexMask &node_mask)
{
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::ClayStrips, GPU_MIN_VERTS_CLAY_STRIPS,
                  offset,
                  {},
                  false,
                  [&](Params &params) {
                    set_mat(params, mat);
                    params.roundness = brush.tip_roundness;
                    params.plane_trim = brush.plane_trim;
                    params.use_plane_trim = (brush.flag & BRUSH_PLANE_TRIM) ? 1 : 0;
                  });
}

bool mesh_plane_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float4x4 &mat,
                      const float3 &plane_normal,
                      const float strength,
                      const float height,
                      const float depth,
                      const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  /* #calc_translations in `plane.cc`. */
  const float3 offset = -plane_normal * ss.cache->radius * strength;
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Plane, GPU_MIN_VERTS_EVEN,
                  offset,
                  {},
                  false,
                  [&](Params &params) {
                    set_mat(params, mat);
                    params.height = height;
                    params.depth = depth;
                  });
}

bool mesh_grab_brush(const Depsgraph &depsgraph,
                     const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const float3 &offset,
                     const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  const bool silhouette = (brush.flag2 & BRUSH_GRAB_SILHOUETTE) != 0;
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::OrigOffset, GPU_MIN_VERTS_GRAB,
                  offset,
                  {},
                  false,
                  [&](Params &params) {
                    if (silhouette) {
                      /* #calc_silhouette_factors. */
                      const float sign = math::sign(
                          math::dot(cache.initial_normal_symm, cache.grab_delta_symm));
                      const float3 test_dir = math::normalize(offset) * sign;
                      for (int i = 0; i < 3; i++) {
                        params.test_dir[i] = test_dir[i];
                      }
                      params.silhouette = 1;
                    }
                  });
}

/* The Pose kernel, after #POSE_GPU_MSL (and so after #kernel_source's helpers). */
/* (In the anonymous namespace, as its declaration with #kernel_source is: defined outside it,
 * it was another symbol and the link failed, 11-23.) */
namespace {

const char *pose_kernel_source = R"MSL(
/* Pose (`sculpt_pose.cc`, #calc_mesh): the summed segment translation of the original position
 * (#pose_translation), by the hide, mask and auto-masking factor; then as
 * #reset_translations_to_original and the deform: `translation += original - position`,
 * `position += translation` (every vertex of the nodes, a zero factor included). */
kernel void mesh_pose(device float *positions [[buffer(0)]],
                      device const float *masks [[buffer(2)]],
                      device const uint4 *tasks [[buffer(3)]],
                      constant Params &p [[buffer(4)]],
                      device const int *node_verts [[buffer(7)]],
                      device const uchar *hide_vert [[buffer(8)]],
                      device const float *orig_positions [[buffer(9)]],
                      device const float *automask [[buffer(17)]],
                      constant float *pose_matrices [[buffer(21)]],
                      device const float *w0 [[buffer(22)]],
                      device const float *w1 [[buffer(23)]],
                      device const float *w2 [[buffer(24)]],
                      device const float *w3 [[buffer(25)]],
                      device const float *w4 [[buffer(26)]],
                      device const float *w5 [[buffer(27)]],
                      device const float *w6 [[buffer(28)]],
                      device const float *w7 [[buffer(29)]],
                      uint group [[threadgroup_position_in_grid]],
                      uint local [[thread_position_in_threadgroup]],
                      uint threads [[threads_per_threadgroup]])
{
  const uint4 task = tasks[group];
  for (uint i = local; i < task.y; i += threads) {
    const uint vert = uint(node_verts[task.x + i]);
    const float3 orig_position = load3(orig_positions, task.w + i);
    float factor = base_factor(p, vert, float3(0.0f), masks, hide_vert);
    if (p.use_automask != 0) {
      factor *= automask[vert];
    }
    float weights[8];
    weights[0] = w0[vert];
    if (p.pose_segments > 1) { weights[1] = w1[vert]; }
    if (p.pose_segments > 2) { weights[2] = w2[vert]; }
    if (p.pose_segments > 3) { weights[3] = w3[vert]; }
    if (p.pose_segments > 4) { weights[4] = w4[vert]; }
    if (p.pose_segments > 5) { weights[5] = w5[vert]; }
    if (p.pose_segments > 6) { weights[6] = w6[vert]; }
    if (p.pose_segments > 7) { weights[7] = w7[vert]; }
    float3 translation = pose_translation(pose_matrices, p.pose_segments, orig_position, weights);
    translation = translation * factor;
    const float3 position = load3(positions, vert);
    translation += orig_position - position;
    positions[vert * 3] = position.x + translation.x;
    positions[vert * 3 + 1] = position.y + translation.y;
    positions[vert * 3 + 2] = position.z + translation.z;
  }
}
)MSL";

}  // namespace

bool mesh_pose_brush(const Depsgraph &depsgraph,
                     const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const pose::IKChain &chain,
                     const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || g_switches.no_pose ||
      eBrushDeformTarget(brush.deform_target) != BRUSH_DEFORM_TARGET_GEOMETRY)
  {
    return false;
  }
  PoseGpuSegments segments;
  if (!pose_gpu_segments_fill(chain, segments)) {
    return false;
  }
  Vector<Span<float>> weights;
  for (const pose::IKChainSegment &segment : chain.segments) {
    weights.append(segment.weights.as_span());
  }
  DabExtra extra;
  extra.pose_matrices = segments.matrices.as_span();
  extra.pose_weights = weights.as_span();
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Pose,
                  GPU_MIN_VERTS_GRAB,
                  float3(0.0f),
                  {},
                  false,
                  [&](Params &params) {
                    /* (No front-face factor, texture or falloff in `sculpt_pose.cc`.) */
                    params.front_face = 0;
                    params.tex.enabled = 0;
                    params.pose_segments = segments.segments_num;
                  },
                  {},
                  extra);
}

bool mesh_elastic_deform_brush(const Depsgraph &depsgraph,
                               const Sculpt &sd,
                               Object &object,
                               const Brush &brush,
                               const KelvinletParams &kelvinlet,
                               const float3 &grab_delta,
                               const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || g_switches.no_elastic) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  const int type = int(brush.elastic_deform_type);
  if (type < 0 || type > 4) {
    return false;
  }
  /* Grab's pass and minimum (it restores each step as Grab), in its elastic mode. */
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::OrigOffset,
                  GPU_MIN_VERTS_GRAB,
                  grab_delta,
                  {},
                  false,
                  [&](Params &params) {
                    params.mode = 2;
                    /* (No front-face factor, texture or silhouette in `elastic_deform.cc`.) */
                    params.front_face = 0;
                    params.silhouette = 0;
                    params.tex.enabled = 0;
                    params.elastic = type;
                    params.elastic_scale = cache.bstrength * 20.0f;
                    params.kv_a = kelvinlet.a;
                    params.kv_b = kelvinlet.b;
                    params.kv_c = kelvinlet.c;
                    params.kv_f = kelvinlet.f;
                    const float *rs = kelvinlet.radius_scaled;
                    for (int k = 0; k < 3; k++) {
                      params.kv_rs[k] = rs[k];
                    }
                    if (type == 1) {
                      /* #BKE_kelvinlet_grab_biscale's divisor. */
                      params.kv_denom = (1.0f / rs[0]) - (1.0f / rs[1]);
                    }
                    else if (type == 2) {
                      /* #BKE_kelvinlet_grab_triscale's weights and divisor. */
                      float weights[3];
                      weights[0] = 1.0f;
                      weights[1] = -((pow2f(rs[2]) - pow2f(rs[0])) /
                                     (pow2f(rs[2]) - pow2f(rs[1])));
                      weights[2] = ((pow2f(rs[1]) - pow2f(rs[0])) /
                                    (pow2f(rs[2]) - pow2f(rs[1])));
                      for (int k = 0; k < 3; k++) {
                        params.kv_w[k] = weights[k];
                      }
                      params.kv_denom = (weights[0] / rs[0] + weights[1] / rs[1] +
                                         weights[2] / rs[2]);
                    }
                    for (int k = 0; k < 3; k++) {
                      params.plane[k] = cache.sculpt_normal_symm[k];
                    }
                  });
}

bool mesh_thumb_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float3 &offset,
                      const IndexMask &node_mask)
{
  /* Draw Sharp's pass (the same math), with Grab's minimum (it restores each step as Grab). */
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::OrigOffset,
                  GPU_MIN_VERTS_GRAB,
                  offset,
                  {},
                  false,
                  {});
}

bool mesh_draw_sharp_brush(const Depsgraph &depsgraph,
                           const Sculpt &sd,
                           Object &object,
                           const Brush &brush,
                           const float3 &offset,
                           const IndexMask &node_mask)
{
  return mesh_dab(
      depsgraph, sd, object, brush, node_mask, Pass::OrigOffset, GPU_MIN_VERTS_LIGHT, offset, {}, false, {});
}

/* -------------------------------------------------------------------- */
/** \name Fused plane dabs
 * \{ */

namespace {

/** The node search left the dab's plane to its brush pass (#mesh_plane_fused_defer). */
struct FusedDeferred {
  const Object *object = nullptr;
  const StrokeCache *cache = nullptr;
} g_fused_deferred;

}  // namespace

bool mesh_plane_fused_wanted(const Sculpt &sd,
                             const Object &object,
                             const Brush &brush,
                             const MeshFusedKind kind,
                             const IndexMask *brush_nodes)
{
  g_fused_deferred = {};
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || (brush_nodes && brush_nodes->is_empty())) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  if (pbvh.type() != bke::pbvh::Type::Mesh) {
    return false;
  }
  /* The stroke's switches (a stroke's first step reads them). */
  note_stroke(cache);
  if (g_switches.off || g_switches.fused_off || g_switches.no_area) {
    return false;
  }
  /* The plane is the area sample's, made afresh each step from the current surface (a stroke that
   * doesn't accumulate samples its undo copies, and its node search and the brush pass could
   * disagree on the nodes), on the stroke's main pass (the others mirror its plane). */
  if (brush.sculpt_plane != SCULPT_DISP_DIR_AREA || !cache.accum ||
      !stroke_is_main_symmetry_pass(cache) ||
      ELEM(brush.stroke_method, BRUSH_STROKE_ANCHORED, BRUSH_STROKE_DRAG_DOT) ||
      brush.deform_target == BRUSH_DEFORM_TARGET_CLOTH_SIM || !settings_supported(sd, cache, brush))
  {
    return false;
  }
  if (kind != MeshFusedKind::Plane && (brush.flag & (BRUSH_ORIGINAL_PLANE | BRUSH_ORIGINAL_NORMAL)))
  {
    return false;
  }
  if (kind == MeshFusedKind::Plane &&
      (brush.stabilize_normal > 0.0f || brush.stabilize_plane > 0.0f))
  {
    /* The Plane brush's stabilized plane (#calc_stabilized_plane) is a rolling average kept in
     * the stroke cache, made on the CPU from each sample (Trim uses it). */
    return false;
  }
  if (kind != MeshFusedKind::Clay) {
    /* The brush's space needs the stroke's direction; the tilt needs the view. */
    if (math::is_zero(cache.grab_delta_symm) || cache.vc == nullptr ||
        cache.vc->rv3d == nullptr || cache.vc->obact == nullptr)
    {
      return false;
    }
    /* Auto-smooth and gravity run over the dab's nodes after the brush: the usual ones, not the
     * expected ones. */
    if (brush.autosmooth_factor > 0.0f || cache.supports_gravity) {
      return false;
    }
  }
  if (kind == MeshFusedKind::ClayStrips && stroke_is_first_brush_step_of_symmetry_pass(cache)) {
    /* A cube tip skips the first step, and the expected nodes come from the last step's normal. */
    return false;
  }
  /* A texture or auto-masking: the two calls. (The stroke's auto-masking cache is only made after
   * the node search: asked from the settings.) */
  if (const MTex *mtex = BKE_brush_mask_texture_get(&brush, PaintMode::Sculpt)) {
    if (mtex->tex) {
      return false;
    }
  }
  if (auto_mask::is_enabled(sd.paint, object, &brush)) {
    return false;
  }
  if (!ss.deform_imats.is_empty() || ShapeKeyData::from_object(const_cast<Object &>(object))) {
    return false;
  }
  /* The dab's size. A stroke whose dabs are far too small stops asking (each ask with nodes costs
   * the caller a node search), until its radius grows. */
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  if (brush_nodes == nullptr) {
    return !(s.fused_small_cache == &cache && cache.radius <= s.fused_small_radius * 1.2f);
  }
  const int64_t verts = mask_verts_num(pbvh.nodes<bke::pbvh::MeshNode>(), *brush_nodes);
  if (dab_big_enough(verts, fused_min_verts(kind))) {
    return true;
  }
  if (verts < fused_min_verts(kind) / 2) {
    s.fused_small_cache = &cache;
    s.fused_small_radius = cache.radius;
  }
  return false;
}

void mesh_plane_fused_defer(const Object &object)
{
  g_fused_deferred.object = &object;
  g_fused_deferred.cache = object.runtime->sculpt_session->cache;
}

bool mesh_plane_fused_take(const Object &object)
{
  const FusedDeferred deferred = std::exchange(g_fused_deferred, {});
  return deferred.object == &object && deferred.cache != nullptr &&
         deferred.cache == object.runtime->sculpt_session->cache;
}

float mesh_plane_fused_margin()
{
  return g_switches.fused_tight ? -0.25f : 0.1f;
}

bool mesh_plane_fused_dab(const Depsgraph &depsgraph,
                          const Sculpt &sd,
                          Object &object,
                          const Brush &brush,
                          const MeshFusedKind kind,
                          const IndexMask &sample_nodes,
                          const IndexMask &brush_nodes,
                          const float displace,
                          const float strength,
                          const float height,
                          const float depth,
                          MeshFusedResult &r_result,
                          const FunctionRef<void(const MeshFusedResult &)> before_bounds)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || sample_nodes.is_empty() ||
      !mesh_plane_fused_wanted(sd, object, brush, kind, &brush_nodes))
  {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  FusedDab fused;
  fused.kind = kind;
  fused.sample_mask = &sample_nodes;
  fused.result = &r_result;
  fused.before_bounds = before_bounds;
  /* #area_normal_and_center_get_position_radius, #area_normal_and_center_get_normal_radius. */
  float normal_radius = cache.radius;
  float position_radius = cache.radius;
  if (brush.ob_mode == OB_MODE_SCULPT) {
    normal_radius *= brush.normal_radius_factor;
    if (brush.sculpt_brush_type == SCULPT_BRUSH_TYPE_PLANE && brush.area_radius_factor > 0.0f) {
      position_radius *= brush.area_radius_factor;
      if (brush.flag2 & BRUSH_AREA_RADIUS_PRESSURE) {
        position_radius *= cache.pressure;
      }
    }
    else {
      position_radius *= brush.normal_radius_factor;
    }
  }
  for (int i = 0; i < 3; i++) {
    fused.area.location[i] = cache.location_symm[i];
    fused.area.view_normal[i] = cache.view_normal_symm[i];
    fused.plane.location[i] = cache.location_symm[i];
    fused.plane.scale[i] = cache.scale[i];
    fused.plane.grab_delta[i] = cache.grab_delta_symm[i];
  }
  fused.area.position_radius_sq = position_radius * position_radius;
  fused.area.normal_radius_sq = normal_radius * normal_radius;
  fused.area.position_radius_inv = math::rcp(position_radius);
  fused.area.normal_radius_inv = math::rcp(normal_radius);
  fused.area.use_center = 1;
  fused.area.use_normal = 1;
  fused.plane.radius = cache.radius;
  fused.plane.displace = displace;
  fused.plane.strength = strength;
  fused.plane.tip_scale_x = brush.tip_scale_x;
  fused.plane.flip = cache.bstrength < 0.0f ? 1 : 0;
  fused.plane.kind = int(kind);
  if (kind != MeshFusedKind::Clay) {
    /* As #tilt_apply_to_normal (the same expressions, the same rounding). */
    const float4x4 &object_to_world = cache.vc->obact->object_to_world();
    const float4x4 &world_to_object = cache.vc->obact->world_to_object();
    for (int col = 0; col < 3; col++) {
      for (int row = 0; row < 3; row++) {
        fused.plane.object_to_world[col * 3 + row] = object_to_world[col][row];
        fused.plane.world_to_object[col * 3 + row] = world_to_object[col][row];
      }
    }
    const float4x4 view_inverse(cache.vc->rv3d->viewinv);
    constexpr float tilt_sensitivity = 0.7f;
    const float rot_max = M_PI_2 * brush.tilt_strength_factor * tilt_sensitivity;
    const float3 axis_1 = view_inverse.x_axis();
    const float3 axis_2 = view_inverse.y_axis();
    for (int i = 0; i < 3; i++) {
      fused.plane.axis_1[i] = axis_1[i];
      fused.plane.axis_2[i] = axis_2[i];
    }
    fused.plane.angle_1 = cache.tilt.y * rot_max;
    fused.plane.angle_2 = cache.tilt.x * rot_max;
  }
  DabExtra extra;
  extra.fused = &fused;
  const Pass pass = kind == MeshFusedKind::Plane      ? Pass::Plane :
                    kind == MeshFusedKind::ClayStrips ? Pass::ClayStrips :
                                                        Pass::Offset;
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  brush_nodes,
                  pass,
                  fused_min_verts(kind),
                  float3(0.0f),
                  {},
                  true,
                  [&](Params &params) {
                    switch (kind) {
                      case MeshFusedKind::Plane:
                        params.height = height;
                        params.depth = depth;
                        break;
                      case MeshFusedKind::ClayStrips:
                        params.roundness = brush.tip_roundness;
                        params.plane_trim = brush.plane_trim;
                        params.use_plane_trim = (brush.flag & BRUSH_PLANE_TRIM) ? 1 : 0;
                        break;
                      case MeshFusedKind::Clay:
                        params.mode = 2;
                        params.strength = strength;
                        break;
                    }
                  },
                  {},
                  extra);
}

void mesh_plane_fused_missed()
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  s.fused_stats[2]++;
}

/** \} */

bool mesh_area_sums(const Depsgraph &depsgraph,
                    const Object &object,
                    const IndexMask &node_mask,
                    const MeshAreaParams &params,
                    MeshAreaSums &r_sums)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  /* Only during strokes (#begin_call reads the switches per stroke). */
  if (ss.cache == nullptr) {
    return false;
  }
  if (!ss.cache->accum && mesh_queue_pending()) {
    /* A sample of the original positions in a stroke with queued dabs: on the CPU, which reads
     * nothing they write (on the GPU it would wait for them). */
    return false;
  }
  note_stroke(*ss.cache);
  if (g_switches.off || g_switches.no_area || node_mask.is_empty()) {
    return false;
  }
  if (!dab_big_enough(
          mask_verts_num(bke::object::pbvh_get(object)->nodes<bke::pbvh::MeshNode>(), node_mask),
          GPU_MIN_VERTS_AREA))
  {
    return false;
  }
  const Span<float3> positions = bke::pbvh::vert_positions_eval(depsgraph, object);
  const Span<float3> normals = bke::pbvh::vert_normals_eval(depsgraph, object);
  if (positions.is_empty() || normals.size() != positions.size()) {
    return false;
  }
  const Mesh &mesh = *id_cast<const Mesh *>(object.data);
  const bke::AttributeAccessor attributes = mesh.attributes();
  const VArraySpan hide_vert = *attributes.lookup<bool>(".hide_vert", bke::AttrDomain::Point);
  const bool use_orig = ss.cache && !ss.cache->accum;
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();

  int64_t tasks_num = 0;
  Array<float> node_sums;
  Shared &s = shared();
  {
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s) || !begin_call(s, *ss.cache) ||
          !ensure_node_verts(s, nodes, node_mask))
      {
        return false;
      }
      Vector<int> task_nodes;
      int64_t verts_num = 0;
      node_mask.foreach_index([&](const int i) {
        if (s.node_unique[i] > 0) {
          task_nodes.append(i);
          verts_num += s.node_unique[i];
        }
      });
      if (task_nodes.is_empty()) {
        return false;
      }
      bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
      Array<bool> has_orig(task_nodes.size(), false);
      if (use_orig && !ensure_orig(s, object, nodes, task_nodes, has_orig)) {
        return false;
      }
      Vector<Task> tasks(task_nodes.size());
      for (const int64_t k : task_nodes.index_range()) {
        const int i = task_nodes[k];
        tasks[k] = {uint32_t(s.node_first[i]),
                    uint32_t(s.node_unique[i]),
                    has_orig[k] ? 1u : 0u,
                    uint32_t(s.node_unique_first[i])};
      }
      tasks_num = tasks.size();

      AreaParamsCPU area{};
      for (int i = 0; i < 3; i++) {
        area.location[i] = params.location[i];
        area.view_normal[i] = params.view_normal[i];
      }
      area.position_radius_sq = params.position_radius * params.position_radius;
      area.normal_radius_sq = params.normal_radius * params.normal_radius;
      area.position_radius_inv = math::rcp(params.position_radius);
      area.normal_radius_inv = math::rcp(params.normal_radius);
      area.use_center = params.use_center ? 1 : 0;
      area.use_normal = params.use_normal ? 1 : 0;
      area.use_hide_vert = hide_vert.is_empty() ? 0 : 1;

      size_t positions_offset = 0, normals_offset = 0, hide_offset = 0;
      id<MTLBuffer> positions_buffer = wrap(s, positions, positions_offset);
      id<MTLBuffer> normals_buffer = wrap(s, normals, normals_offset);
      id<MTLBuffer> hide_buffer = hide_vert.is_empty() ?
                                      positions_buffer :
                                      wrap(s, Span<bool>(hide_vert), hide_offset);
      id<MTLBuffer> task_buffer = pool_upload(s, 0, tasks.data(), tasks.size() * sizeof(Task));
      id<MTLBuffer> sums_buffer = pool_buffer(s, 1, tasks.size() * 16 * sizeof(float));
      id<MTLBuffer> orig_positions = s.orig_positions ? s.orig_positions : positions_buffer;
      id<MTLBuffer> orig_normals = s.orig_normals ? s.orig_normals : positions_buffer;
      if (positions_buffer == nil || normals_buffer == nil || hide_buffer == nil ||
          task_buffer == nil || sums_buffer == nil)
      {
        return false;
      }
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      [encoder setComputePipelineState:s.area_pipeline];
      [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
      [encoder setBuffer:normals_buffer offset:normals_offset atIndex:1];
      [encoder setBuffer:task_buffer offset:0 atIndex:3];
      [encoder setBytes:&area length:sizeof(area) atIndex:4];
      [encoder setBuffer:sums_buffer offset:0 atIndex:6];
      [encoder setBuffer:s.node_verts offset:0 atIndex:7];
      [encoder setBuffer:hide_buffer offset:hide_offset atIndex:8];
      [encoder setBuffer:orig_positions offset:0 atIndex:9];
      [encoder setBuffer:orig_normals offset:0 atIndex:10];
      [encoder dispatchThreadgroups:MTLSizeMake(tasks.size(), 1, 1)
              threadsPerThreadgroup:MTLSizeMake(group_threads(s.area_pipeline), 1, 1)];
      [encoder endEncoding];
      {
        bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
        commit_and_wait(command_buffer);
      }
      if (command_buffer.error != nil) {
        return false;
      }
      node_sums.reinitialize(tasks_num * 16);
      memcpy(node_sums.data(), sums_buffer.contents, node_sums.as_span().size_in_bytes());
    }
  }
  /* The nodes' sums added (in double: the order differs from the CPU's anyway). */
  double v[16] = {};
  for (const int64_t t : IndexRange(tasks_num)) {
    for (int k = 0; k < 16; k++) {
      v[k] += node_sums[t * 16 + k];
    }
  }
  r_sums.area_cos[0] = float3(float(v[0]), float(v[1]), float(v[2]));
  r_sums.area_cos[1] = float3(float(v[3]), float(v[4]), float(v[5]));
  r_sums.count_co[0] = int(v[6]);
  r_sums.count_co[1] = int(v[7]);
  r_sums.area_nos[0] = float3(float(v[8]), float(v[9]), float(v[10]));
  r_sums.area_nos[1] = float3(float(v[11]), float(v[12]), float(v[13]));
  r_sums.count_no[0] = int(v[14]);
  r_sums.count_no[1] = int(v[15]);
  return true;
}

bool mesh_crease_brush(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float3 &offset,
                       const float strength,
                       const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const float3 sculpt_normal = ss.cache->sculpt_normal_symm;
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Crease, GPU_MIN_VERTS_LIGHT,
                  offset,
                  {},
                  false,
                  [&](Params &params) {
                    params.strength = strength;
                    for (int i = 0; i < 3; i++) {
                      params.sculpt_normal[i] = sculpt_normal[i];
                    }
                  });
}

bool mesh_layer_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      MutableSpan<float> displacement,
                      const Span<float3> base_positions,
                      const Span<float3> base_normals,
                      const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const float strength = ss.cache->bstrength;
  return mesh_dab(
      depsgraph,
      sd,
      object,
      brush,
      node_mask,
      Pass::Layer, GPU_MIN_VERTS_LIGHT,
      float3(0.0f),
      {},
      false,
      [&](Params &params) {
        params.strength = strength;
        params.layer_height = brush.height;
        if (!base_positions.is_empty()) {
          params.layer_persistent = 1;
          params.layer_invert = ss.cache->toggle_settings.invert ? 1 : 0;
        }
      },
      displacement,
      DabExtra{base_positions, base_normals, {}, 0});
}

bool mesh_relax_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float strength,
                      const int iterations,
                      const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  return mesh_dab(
      depsgraph,
      sd,
      object,
      brush,
      node_mask,
      Pass::Relax,
      GPU_MIN_VERTS_HEAVY,
      float3(0.0f),
      {},
      true,
      [&](Params &params) { params.strength = strength; },
      {},
      DabExtra{{}, {}, {}, iterations});
}

bool mesh_surface_smooth_brush(const Depsgraph &depsgraph,
                               const Sculpt &sd,
                               Object &object,
                               const Brush &brush,
                               MutableSpan<float3> laplacian,
                               const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const float strength = ss.cache->bstrength;
  return mesh_dab(
      depsgraph,
      sd,
      object,
      brush,
      node_mask,
      Pass::SurfaceSmooth,
      GPU_MIN_VERTS_HEAVY,
      float3(0.0f),
      {},
      false,
      [&](Params &params) {
        params.strength = strength;
        params.ss_alpha = brush.surface_smooth_shape_preservation;
        params.ss_beta = brush.surface_smooth_current_vertex;
      },
      {},
      DabExtra{{}, {}, laplacian, brush.surface_smooth_iterations});
}

bool mesh_snake_hook_brush(const Depsgraph &depsgraph,
                           const Sculpt &sd,
                           Object &object,
                           const Brush &brush,
                           const float3 &grab_delta,
                           const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  const bool elastic = brush.snake_hook_deform_type == BRUSH_SNAKE_HOOK_DEFORM_ELASTIC;
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::SnakeHook, GPU_MIN_VERTS_EVEN,
                  grab_delta,
                  {},
                  false,
                  [&](Params &params) {
                    params.strength = cache.bstrength;
                    if (elastic) {
                      /* #calc_kelvinet_translation with #BKE_kelvinlet_grab_triscale's constants
                       * (computed as it does). */
                      KelvinletParams kp;
                      BKE_kelvinlet_init_params(&kp, cache.radius, cache.bstrength, 1.0f, 0.4f);
                      const float *rs = kp.radius_scaled;
                      float weights[3];
                      weights[0] = 1.0f;
                      weights[1] = -((pow2f(rs[2]) - pow2f(rs[0])) /
                                     (pow2f(rs[2]) - pow2f(rs[1])));
                      weights[2] = ((pow2f(rs[1]) - pow2f(rs[0])) /
                                    (pow2f(rs[2]) - pow2f(rs[1])));
                      params.elastic = 1;
                      params.elastic_scale = cache.bstrength * 20.0f;
                      params.kv_a = kp.a;
                      params.kv_b = kp.b;
                      params.kv_c = kp.c;
                      for (int k = 0; k < 3; k++) {
                        params.kv_rs[k] = rs[k];
                        params.kv_w[k] = weights[k];
                      }
                      params.kv_denom = (weights[0] / rs[0] + weights[1] / rs[1] +
                                         weights[2] / rs[2]);
                    }
                    if (brush.crease_pinch_factor != 0.5f) {
                      /* #sculpt_project_v3_cache_init on the grab delta, #calc_pinch_influence. */
                      const float len_sq = math::length_squared(grab_delta);
                      params.project_inv = len_sq > FLT_EPSILON ? -1.0f / len_sq : 0.0f;
                      params.pinch = 2.0f * (0.5f - brush.crease_pinch_factor) *
                                     math::length(grab_delta) / cache.radius;
                      params.use_pinch = 1;
                    }
                    if (cache.rake_rotation_symm) {
                      const math::Quaternion &q = *cache.rake_rotation_symm;
                      const float3 axis = math::normalize(q.imaginary_part());
                      params.rake_half_angle = math::safe_acos(q.w);
                      for (int i = 0; i < 3; i++) {
                        params.rake_axis[i] = axis[i];
                      }
                      params.use_rake = 1;
                    }
                  });
}

bool mesh_slide_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr ||
      !ELEM(brush.slide_deform_type,
            BRUSH_SLIDE_DEFORM_DRAG,
            BRUSH_SLIDE_DEFORM_PINCH,
            BRUSH_SLIDE_DEFORM_EXPAND))
  {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  const float3 drag = math::normalize(cache.location_symm - cache.last_location_symm);
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Slide, GPU_MIN_VERTS_HEAVY,
                  drag,
                  {},
                  false,
                  [&](Params &params) {
                    params.strength = cache.bstrength;
                    params.mode = brush.slide_deform_type == BRUSH_SLIDE_DEFORM_PINCH  ? 1 :
                                  brush.slide_deform_type == BRUSH_SLIDE_DEFORM_EXPAND ? 2 :
                                                                                         0;
                  });
}

bool mesh_restore_positions(const Depsgraph &depsgraph, Object &object, IndexMask &r_node_mask,
                            IndexMaskMemory &memory)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  note_stroke(*ss.cache);
  if (g_switches.off) {
    return false;
  }
  if (!ss.deform_imats.is_empty() || ShapeKeyData::from_object(object).has_value()) {
    return false;
  }
  Mesh &mesh = *id_cast<Mesh *>(object.data);
  const MutableSpan<float3> positions = bke::pbvh::vert_positions_eval_for_write(depsgraph,
                                                                                 object);
  if (positions.data() != mesh.vert_positions_for_write().data()) {
    return false;
  }
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const IndexMask leaves = bke::pbvh::all_leaf_nodes(pbvh, memory);
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || !begin_call(s, *ss.cache) || !ensure_node_verts(s, nodes, leaves)) {
      return false;
    }
    Vector<int> candidates;
    int64_t verts_num = 0;
    leaves.foreach_index([&](const int i) {
      if (s.node_unique[i] > 0) {
        candidates.append(i);
        verts_num += s.node_unique[i];
      }
    });
    if (candidates.is_empty() || !dab_big_enough(verts_num, GPU_MIN_VERTS)) {
      return false;
    }
    Array<bool> has_orig(candidates.size());
    if (!ensure_orig(s, object, nodes, candidates, has_orig)) {
      return false;
    }
    Vector<Task> tasks;
    Vector<int> restored;
    int64_t restored_verts = 0;
    for (const int64_t k : candidates.index_range()) {
      if (has_orig[k]) {
        const int i = candidates[k];
        tasks.append({uint32_t(s.node_first[i]),
                      uint32_t(s.node_unique[i]),
                      0,
                      uint32_t(s.node_unique_first[i])});
        restored.append(i);
        restored_verts += s.node_unique[i];
      }
    }
    if (tasks.is_empty()) {
      r_node_mask = {};
      return true;
    }
    if (!dab_big_enough(restored_verts, GPU_MIN_VERTS_GRAB)) {
      return false;
    }
    size_t positions_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(s, positions.as_span(), positions_offset);
    id<MTLBuffer> task_buffer = pool_upload(s, 0, tasks.data(), tasks.size() * sizeof(Task));
    if (positions_buffer == nil || task_buffer == nil) {
      return false;
    }
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setComputePipelineState:s.restore_pipeline];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:task_buffer offset:0 atIndex:3];
    [encoder setBuffer:s.node_verts offset:0 atIndex:7];
    [encoder setBuffer:s.orig_positions offset:0 atIndex:9];
    [encoder dispatchThreadgroups:MTLSizeMake(tasks.size(), 1, 1)
            threadsPerThreadgroup:MTLSizeMake(group_threads(s.restore_pipeline), 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
    r_node_mask = IndexMask::from_indices(restored.as_span(), memory);
  }
  return true;
}

bool mesh_pinch_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float3 &stroke_x,
                      const float3 &stroke_z,
                      const float strength,
                      const IndexMask &node_mask)
{
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Offset,
                  GPU_MIN_VERTS_LIGHT,
                  float3(0.0f),
                  {},
                  false,
                  [&](Params &params) {
                    params.mode = 4;
                    for (int i = 0; i < 3; i++) {
                      params.mat[i] = stroke_x[i];
                      params.mat[3 + i] = stroke_z[i];
                    }
                    params.strength = strength;
                  });
}

bool mesh_clay_thumb_brush(const Depsgraph &depsgraph,
                           const Sculpt &sd,
                           Object &object,
                           const Brush &brush,
                           const float4 &plane,
                           const float strength,
                           const IndexMask &node_mask)
{
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Offset,
                  GPU_MIN_VERTS_LIGHT,
                  float3(0.0f),
                  {},
                  false,
                  [&](Params &params) {
                    params.mode = 5;
                    for (int i = 0; i < 4; i++) {
                      params.plane[i] = plane[i];
                    }
                    params.strength = strength;
                  });
}

bool mesh_rotate_brush(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float angle,
                       const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const float3 axis = ss.cache->sculpt_normal_symm;
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::OrigOffset,
                  GPU_MIN_VERTS_GRAB,
                  float3(0.0f),
                  {},
                  false,
                  [&](Params &params) {
                    params.mode = 1;
                    params.strength = angle;
                    for (int i = 0; i < 3; i++) {
                      params.plane[i] = axis[i];
                    }
                  });
}

bool mesh_multiplane_scrape_brush(const Depsgraph &depsgraph,
                                  const Sculpt &sd,
                                  Object &object,
                                  const Brush &brush,
                                  const float4x4 &mat,
                                  const float4 &plane_0,
                                  const float4 &plane_1,
                                  const float angle,
                                  const float strength,
                                  const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Multiplane,
                  GPU_MIN_VERTS_EVEN,
                  float3(0.0f),
                  {},
                  false,
                  [&](Params &params) {
                    set_mat(params, mat);
                    for (int i = 0; i < 4; i++) {
                      params.plane[i] = plane_0[i];
                      params.plane2[i] = plane_1[i];
                    }
                    params.use_side_filter = angle >= 0.0f ? 1 : 0;
                    params.use_plane_trim = (brush.flag & BRUSH_PLANE_TRIM) ? 1 : 0;
                    params.trim_limit_sq = cache.radius_squared * cache.plane_trim_squared;
                    params.strength = strength;
                  });
}

bool mesh_mask_brush(const Depsgraph &depsgraph,
                     const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const float strength,
                     MutableSpan<float> mask,
                     const IndexMask &node_mask)
{
  return mesh_dab(
      depsgraph,
      sd,
      object,
      brush,
      node_mask,
      Pass::Mask,
      GPU_MIN_VERTS_LIGHT,
      float3(0.0f),
      {},
      false,
      [&](Params &params) { params.strength = strength; },
      mask);
}

bool mesh_face_set_brush(const Depsgraph &depsgraph,
                         const Sculpt &sd,
                         Object &object,
                         const Brush &brush,
                         const float strength,
                         const int face_set_id,
                         MutableSpan<int> face_sets,
                         const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  /* Queued dabs land first (they move the positions read here); the switches read at the stroke's
   * first step. */
  note_stroke(cache);
  if (node_mask.is_empty() || g_switches.off || g_switches.no_face_sets ||
      !settings_supported(sd, cache, brush, false) || (brush.flag & BRUSH_FRONTFACE) ||
      cache.automasking)
  {
    return false;
  }
  TextureParams texture{};
  TextureImage texture_image;
  if (!texture_params(brush, ss, texture, texture_image) || texture.enabled != 0) {
    return false;
  }
  Mesh &mesh = *id_cast<Mesh *>(object.data);
  if (face_sets.size() != mesh.faces_num) {
    return false;
  }
  const Span<float3> positions = bke::pbvh::vert_positions_eval(depsgraph, object);
  const MeshAttributeData attribute_data(mesh);
  const bool use_mask = !attribute_data.mask.is_empty();
  const bool use_hide_poly = !attribute_data.hide_poly.is_empty();
  const Span<bke::pbvh::MeshNode> nodes = bke::object::pbvh_get(object)
                                              ->nodes<bke::pbvh::MeshNode>();
  Vector<int> node_faces;
  Vector<Task> tasks;
  node_mask.foreach_index([&](const int i) {
    const Span<int> faces = nodes[i].faces();
    if (!faces.is_empty()) {
      tasks.append({uint32_t(node_faces.size()), uint32_t(faces.size()), 0u, 0u});
      node_faces.extend(faces);
    }
  });
  if (tasks.is_empty() || !dab_big_enough(node_faces.size(), GPU_MIN_VERTS_LIGHT)) {
    return false;
  }
  Params params{};
  for (int i = 0; i < 3; i++) {
    params.location[i] = cache.location_symm[i];
  }
  params.radius = cache.radius;
  params.hardness = cache.hardness;
  params.curve_preset = brush.curve_distance_falloff_preset;
  params.use_mask = use_mask ? 1 : 0;
  params.use_hide_poly = use_hide_poly ? 1 : 0;
  params.lut_size = CURVE_LUT_SIZE;
  params.strength = strength;
  params.face_set_id = face_set_id;
  static float lut[CURVE_LUT_SIZE];
  if (eBrushCurvePreset(brush.curve_distance_falloff_preset) == BRUSH_CURVE_CUSTOM) {
    for (int i = 0; i < CURVE_LUT_SIZE; i++) {
      lut[i] = BKE_curvemapping_evaluateF(
          brush.curve_distance_falloff, 0, float(i) / float(CURVE_LUT_SIZE - 1));
    }
  }

  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.face_set_pipeline == nil) {
      return false;
    }
    size_t positions_offset = 0, mask_offset = 0, hide_poly_offset = 0, faces_offset = 0,
           corners_offset = 0, face_sets_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(s, positions, positions_offset);
    if (positions_buffer == nil) {
      return false;
    }
    id<MTLBuffer> mask_buffer = use_mask ? wrap(s, Span<float>(attribute_data.mask), mask_offset) :
                                           positions_buffer;
    id<MTLBuffer> hide_poly_buffer = use_hide_poly ?
                                         wrap(s, Span<bool>(attribute_data.hide_poly),
                                              hide_poly_offset) :
                                         positions_buffer;
    id<MTLBuffer> faces_buffer = wrap(s, mesh.faces().data(), faces_offset);
    id<MTLBuffer> corners_buffer = wrap(s, mesh.corner_verts(), corners_offset);
    id<MTLBuffer> face_sets_buffer = wrap(s, face_sets.as_span(), face_sets_offset);
    id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tasks.data()
                                                      length:tasks.size() * sizeof(Task)
                                                     options:MTLResourceStorageModeShared];
    id<MTLBuffer> node_faces_buffer = [s.device
        newBufferWithBytes:node_faces.data()
                    length:node_faces.size() * sizeof(int)
                   options:MTLResourceStorageModeShared];
    if (mask_buffer == nil || hide_poly_buffer == nil || faces_buffer == nil ||
        corners_buffer == nil || face_sets_buffer == nil || task_buffer == nil ||
        node_faces_buffer == nil)
    {
      return false;
    }
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:mask_buffer offset:mask_offset atIndex:2];
    [encoder setBuffer:task_buffer offset:0 atIndex:3];
    [encoder setBytes:&params length:sizeof(params) atIndex:4];
    [encoder setBytes:lut length:sizeof(lut) atIndex:5];
    [encoder setBuffer:face_sets_buffer offset:face_sets_offset atIndex:6];
    [encoder setBuffer:node_faces_buffer offset:0 atIndex:7];
    [encoder setBuffer:hide_poly_buffer offset:hide_poly_offset atIndex:8];
    [encoder setBuffer:faces_buffer offset:faces_offset atIndex:9];
    [encoder setBuffer:corners_buffer offset:corners_offset atIndex:10];
    [encoder setComputePipelineState:s.face_set_pipeline];
    [encoder dispatchThreadgroups:MTLSizeMake(tasks.size(), 1, 1)
            threadsPerThreadgroup:MTLSizeMake(group_threads(s.face_set_pipeline), 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.gpu_dabs++;
  }
  return true;
}

bool mesh_vdm_brush(const Depsgraph &depsgraph,
                    const Sculpt &sd,
                    Object &object,
                    const Brush &brush,
                    const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.cache->radial_symmetry_pass != 0 || brush.mtex.tex == nullptr ||
      brush.mtex.brush_map_mode != MTEX_MAP_MODE_AREA)
  {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  {
    /* Only a texture the GPU samples as the CPU does, with the area plane mapping (decided here:
     * the dab's set-up below can't decline). */
    TextureParams texture{};
    TextureImage texture_image;
    if (!texture_params(brush, ss, texture, texture_image) || texture.enabled == 0 ||
        texture.map_mode != 3)
    {
      return false;
    }
  }
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::Offset,
                  GPU_MIN_VERTS_LIGHT,
                  float3(0.0f),
                  {},
                  false,
                  [&](Params &params) {
                    params.mode = 7;
                    params.vdm = 1;
                    params.vdm_strength = cache.bstrength;
                    for (int i = 0; i < 3; i++) {
                      params.vdm_size_inv[i] = math::safe_divide(1.0f,
                                                                 pow2f(brush.mtex.size[i]));
                    }
                    for (int i = 0; i < 3; i++) {
                      for (int j = 0; j < 3; j++) {
                        params.vdm_mat[i * 3 + j] = cache.brush_local_mat_inv[i][j];
                      }
                    }
                    params.vdm_flip = int(cache.mirror_symmetry_pass);
                  },
                  {},
                  [] {
                    DabExtra extra;
                    extra.vdm = true;
                    return extra;
                  }());
}

bool mesh_enhance_details_brush(const Depsgraph &depsgraph,
                                const Sculpt &sd,
                                Object &object,
                                const Brush &brush,
                                const float strength,
                                const Span<float3> detail_directions,
                                const IndexMask &node_mask)
{
  if (detail_directions.size() != id_cast<const Mesh *>(object.data)->verts_num) {
    return false;
  }
  DabExtra extra;
  extra.detail_directions = detail_directions;
  return mesh_dab(
      depsgraph,
      sd,
      object,
      brush,
      node_mask,
      Pass::Offset,
      GPU_MIN_VERTS_LIGHT,
      float3(0.0f),
      {},
      false,
      [&](Params &params) {
        params.mode = 6;
        params.strength = strength;
      },
      {},
      extra);
}

bool mesh_smooth_mask_brush(const Depsgraph &depsgraph,
                            const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            const Span<float> strengths,
                            MutableSpan<float> mask,
                            const IndexMask &node_mask)
{
  if (brush.mtex.tex != nullptr || strengths.is_empty()) {
    return false;
  }
  return mesh_dab(depsgraph,
                  sd,
                  object,
                  brush,
                  node_mask,
                  Pass::SmoothMask,
                  GPU_MIN_VERTS_HEAVY,
                  float3(0.0f),
                  strengths,
                  false,
                  {},
                  mask);
}

bool mesh_filter(const Depsgraph &depsgraph,
                 Object &object,
                 const MeshFilterKind kind,
                 const float strength,
                 const bool use_original_position,
                 const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const filter::Cache *filter_cache = ss.filter_cache;
  if (filter_cache == nullptr) {
    return false;
  }
  Shared &s = shared();
  {
    /* A filter's undo copies are its own (a new filter cache may sit where the last one was:
     * #mesh_stroke_begin is called when one is made). */
    std::lock_guard lock(s.mutex);
    /* In a batch (#mesh_filter_batch) the filter's last iteration may still run on the GPU: this
     * one goes behind it on the same queue, which keeps them in order. A step the GPU declines
     * waits for it first (#mesh_gpu_wait in the filter). */
    /* (Relax reads the normals, updated from the positions before its step: always waited for.) */
    if (ELEM(kind, MeshFilterKind::Relax, MeshFilterKind::RelaxFaceSets) ||
        !(s.filter_batch && s.pending.command_buffer != nil && s.pending_filter == filter_cache))
    {
      wait_pending(s);
    }
    s.call_start = CACurrentMediaTime();
    begin_owner(s, filter_cache, filter_cache->iteration_count == 0);
  }
  if (g_switches.fixed_seed && filter_cache->iteration_count == 0) {
    /* Tests: the CPU and the GPU run draw the same "random" numbers (before anything can decline
     * the step, so the CPU run too). */
    ss.filter_cache->random_seed = 12345;
  }
  if (g_switches.off || node_mask.is_empty() || filter_cache->automasking) {
    return false;
  }
  if (!(filter_cache->enabled_axis[0] && filter_cache->enabled_axis[1] &&
        filter_cache->enabled_axis[2]))
  {
    return false;
  }
  if (!ss.deform_imats.is_empty() || ShapeKeyData::from_object(object).has_value()) {
    return false;
  }
  if (kind == MeshFilterKind::Smooth && !ss.boundary_info_cache) {
    return false;
  }
  const bool relax_kind = ELEM(kind, MeshFilterKind::Relax, MeshFilterKind::RelaxFaceSets);
  if (relax_kind && (g_switches.no_filter_relax || !ss.boundary_info_cache)) {
    return false;
  }
  if (kind == MeshFilterKind::EnhanceDetails &&
      (g_switches.no_enhance || filter_cache->detail_directions.size() !=
                                    id_cast<const Mesh *>(object.data)->verts_num))
  {
    return false;
  }
  if (kind == MeshFilterKind::SurfaceSmooth &&
      (g_switches.no_filter_surface || filter_cache->surface_smooth_laplacian_disp.size() !=
                                           id_cast<const Mesh *>(object.data)->verts_num))
  {
    return false;
  }
  if (kind == MeshFilterKind::Sharpen) {
    const int verts_num = id_cast<const Mesh *>(object.data)->verts_num;
    if (g_switches.no_sharpen || filter_cache->sharpen_factor.size() != verts_num ||
        filter_cache->detail_directions.size() != verts_num)
    {
      return false;
    }
  }
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  if (!dab_big_enough(mask_verts_num(nodes, node_mask),
                      kind == MeshFilterKind::Smooth  ? GPU_MIN_VERTS :
                      ELEM(kind,
                           MeshFilterKind::Sharpen,
                           MeshFilterKind::SurfaceSmooth,
                           MeshFilterKind::Relax,
                           MeshFilterKind::RelaxFaceSets) ?
                                                        GPU_MIN_VERTS_FILTER_NEIGHBORS :
                                                        GPU_MIN_VERTS_FILTER))
  {
    return false;
  }

  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  Mesh &mesh = *id_cast<Mesh *>(object.data);
  const MeshAttributeData attribute_data(mesh);
  const bool use_mask = !attribute_data.mask.is_empty();
  const bool use_hide_vert = !attribute_data.hide_vert.is_empty();
  const bool use_hide_poly = !attribute_data.hide_poly.is_empty();
  /* Relax: the normals from the positions before the step (#calc_relax_filter updates them first;
   * the update goes through this module, so before its lock). */
  Span<float3> relax_normals;
  if (relax_kind) {
    bke::pbvh::update_normals(depsgraph, object, pbvh);
    relax_normals = bke::pbvh::vert_normals_eval(depsgraph, object);
    if (relax_normals.size() != mesh.verts_num) {
      return false;
    }
  }

  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || !ensure_node_verts(s, nodes, node_mask)) {
      return false;
    }
    Vector<Task> tasks;
    Vector<int> task_nodes;
    node_mask.foreach_index([&](const int i) {
      const int64_t total = s.node_first[i + 1] - s.node_first[i];
      if (total == 0) {
        return;
      }
      tasks.append({uint32_t(s.node_first[i]),
                    uint32_t(s.node_unique[i]),
                    uint32_t(total),
                    uint32_t(s.node_unique_first[i])});
      task_nodes.append(i);
    });
    if (tasks.is_empty()) {
      return false;
    }
    if (ELEM(kind, MeshFilterKind::Smooth, MeshFilterKind::Relax, MeshFilterKind::RelaxFaceSets)) {
      /* Mesh boundaries keep the CPU's boundary rules: the whole filter on the CPU then. */
      const BitVector<> &boundary = ss.boundary_info_cache->verts;
      for (const int i : task_nodes) {
        if (s.node_boundary[i] == -1) {
          bool found = false;
          if (!boundary.is_empty()) {
            for (const int vert : nodes[i].verts()) {
              if (boundary[vert]) {
                found = true;
                break;
              }
            }
          }
          s.node_boundary[i] = found ? 1 : 0;
        }
        if (s.node_boundary[i] == 1) {
          return false;
        }
      }
    }
    Array<bool> has_orig(task_nodes.size());
    if (!ensure_orig(s, object, nodes, task_nodes, has_orig) || has_orig.as_span().contains(false))
    {
      return false;
    }
    /* Taken for writing only now, once the GPU takes the step (a declined step leaves the mesh as
     * the CPU path would find it). */
    const PositionDeformData position_data(depsgraph, object);
    const MutableSpan<float3> positions = bke::pbvh::vert_positions_eval_for_write(depsgraph,
                                                                                   object);
    if (positions.data() != mesh.vert_positions().data() ||
        position_data.eval.data() != positions.data())
    {
      return false;
    }
    /* Development (`sculpt_verify_`): Sharpen's step checked against the CPU's from the same
     * positions (#filter::sharit::sharpen_verify_mesh), so not batched. */
    const bool verify_sharpen = ELEM(kind,
                                     MeshFilterKind::Sharpen,
                                     MeshFilterKind::SurfaceSmooth,
                                     MeshFilterKind::Relax,
                                     MeshFilterKind::RelaxFaceSets) &&
                                g_switches.verify;
    Array<float3> verify_before, verify_laplacian_before, verify_normals;
    if (verify_sharpen) {
      wait_pending(s);
      verify_before = Array<float3>(positions.as_span());
      if (relax_kind) {
        verify_normals = Array<float3>(relax_normals);
      }
      if (kind == MeshFilterKind::SurfaceSmooth) {
        verify_laplacian_before = filter_cache->surface_smooth_laplacian_disp;
      }
    }

    size_t positions_offset = 0, mask_offset = 0, hide_vert_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(s, positions.as_span(), positions_offset);
    if (positions_buffer == nil) {
      return false;
    }
    id<MTLBuffer> mask_buffer = use_mask ? wrap(s, Span<float>(attribute_data.mask), mask_offset) :
                                           positions_buffer;
    id<MTLBuffer> hide_vert_buffer = use_hide_vert ?
                                         wrap(s, Span<bool>(attribute_data.hide_vert),
                                              hide_vert_offset) :
                                         positions_buffer;
    /* In a batch, an earlier iteration may still read the pool's buffers: its own ones then. */
    id<MTLBuffer> task_buffer =
        s.filter_batch ?
            [s.device newBufferWithBytes:tasks.data()
                                  length:tasks.size() * sizeof(Task)
                                 options:MTLResourceStorageModeShared] :
            pool_upload(s, 0, tasks.data(), tasks.size() * sizeof(Task));
    id<MTLBuffer> bounds_buffer =
        s.filter_batch ? [s.device newBufferWithLength:tasks.size() * 6 * sizeof(float)
                                               options:MTLResourceStorageModeShared] :
                         pool_buffer(s, 1, tasks.size() * 6 * sizeof(float));
    if (mask_buffer == nil || hide_vert_buffer == nil || task_buffer == nil ||
        bounds_buffer == nil)
    {
      return false;
    }
    Params params{};
    params.use_mask = use_mask ? 1 : 0;
    params.use_hide_vert = use_hide_vert ? 1 : 0;
    params.use_hide_poly = use_hide_poly ? 1 : 0;
    params.strength = kind == MeshFilterKind::EnhanceDetails ? -std::abs(strength) : strength;
    params.mode = kind == MeshFilterKind::Scale          ? 1 :
                  kind == MeshFilterKind::Sphere         ? 2 :
                  kind == MeshFilterKind::Random         ? 3 :
                  kind == MeshFilterKind::EnhanceDetails ? 4 :
                                                           0;
    params.random_seed = filter_cache->random_seed;
    params.use_original = use_original_position ? 1 : 0;
    params.sharpen_ratio = filter_cache->sharpen_smooth_ratio;
    params.sharpen_intensify = filter_cache->sharpen_intensify_detail_strength;
    params.ss_alpha = filter_cache->surface_smooth_shape_preservation;
    params.ss_beta = filter_cache->surface_smooth_current_vertex;
    params.ss_check_loose = 1;
    params.relax_filter_face_sets = kind == MeshFilterKind::RelaxFaceSets ? 1 : 0;
    /* #calc_relax_face_sets_filter: every third iteration relaxes the whole mesh. */
    params.relax_face_sets = !(filter_cache->iteration_count % 3 == 0) ? 1 : 0;
    params.use_face_sets = attribute_data.face_sets.is_empty() ? 0 : 1;

    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:mask_buffer offset:mask_offset atIndex:2];
    [encoder setBuffer:task_buffer offset:0 atIndex:3];
    [encoder setBytes:&params length:sizeof(params) atIndex:4];
    [encoder setBuffer:s.node_verts offset:0 atIndex:7];
    [encoder setBuffer:hide_vert_buffer offset:hide_vert_offset atIndex:8];
    const MTLSize groups = MTLSizeMake(tasks.size(), 1, 1);
    if (ELEM(kind,
             MeshFilterKind::Smooth,
             MeshFilterKind::Sharpen,
             MeshFilterKind::SurfaceSmooth,
             MeshFilterKind::Relax,
             MeshFilterKind::RelaxFaceSets))
    {
      const bool sharpen = kind == MeshFilterKind::Sharpen;
      const bool surface = kind == MeshFilterKind::SurfaceSmooth;
      const bool relax = relax_kind;
      const OffsetIndices<int> faces = mesh.faces();
      const Span<int> corner_verts = mesh.corner_verts();
      const GroupedSpan<int> vert_to_face = mesh.vert_to_face_map();
      size_t faces_offset = 0, corners_offset = 0, map_offsets_offset = 0, map_offset = 0,
             hide_poly_offset = 0;
      id<MTLBuffer> faces_buffer = wrap(s, faces.data(), faces_offset);
      id<MTLBuffer> corners_buffer = wrap(s, corner_verts, corners_offset);
      id<MTLBuffer> map_offsets_buffer = wrap(s, vert_to_face.offsets.data(), map_offsets_offset);
      id<MTLBuffer> map_buffer = vert_to_face.data.is_empty() ?
                                     positions_buffer :
                                     wrap(s, vert_to_face.data, map_offset);
      id<MTLBuffer> hide_poly_buffer = use_hide_poly ?
                                           wrap(s, Span<bool>(attribute_data.hide_poly),
                                                hide_poly_offset) :
                                           positions_buffer;
      const size_t scratch_size = std::max<size_t>(positions.size_in_bytes(), 16);
      if (s.scratch == nil || s.scratch.length < scratch_size) {
        s.scratch = nil;
        s.scratch = [s.device newBufferWithLength:scratch_size
                                          options:MTLResourceStorageModePrivate];
      }
      size_t sharpen_offset = 0, details_offset = 0;
      id<MTLBuffer> sharpen_buffer = sharpen ? wrap(s,
                                                    filter_cache->sharpen_factor.as_span(),
                                                    sharpen_offset) :
                                               positions_buffer;
      id<MTLBuffer> details_buffer = sharpen ? wrap(s,
                                                    filter_cache->detail_directions.as_span(),
                                                    details_offset) :
                                               positions_buffer;
      if (faces_buffer == nil || corners_buffer == nil || map_offsets_buffer == nil ||
          map_buffer == nil || hide_poly_buffer == nil || s.scratch == nil ||
          sharpen_buffer == nil || details_buffer == nil ||
          (sharpen && s.filter_sharpen_pipeline == nil))
      {
        [encoder endEncoding];
        return false;
      }
      size_t laplacian_offset = 0;
      id<MTLBuffer> laplacian_buffer = surface ?
                                           wrap(s,
                                                filter_cache->surface_smooth_laplacian_disp.as_span(),
                                                laplacian_offset) :
                                           positions_buffer;
      size_t normals_offset = 0, face_sets_offset = 0;
      id<MTLBuffer> normals_buffer = relax ? wrap(s, relax_normals, normals_offset) :
                                             positions_buffer;
      id<MTLBuffer> face_sets_buffer = (relax && !attribute_data.face_sets.is_empty()) ?
                                           wrap(s, attribute_data.face_sets, face_sets_offset) :
                                           positions_buffer;
      if (normals_buffer == nil || face_sets_buffer == nil ||
          (relax && s.filter_relax_pipeline == nil))
      {
        [encoder endEncoding];
        return false;
      }
      if (surface || relax) {
        const size_t factors_size = std::max<size_t>(positions.size() * sizeof(float), 16);
        if (s.factors == nil || s.factors.length < factors_size) {
          s.factors = nil;
          s.factors = [s.device newBufferWithLength:factors_size
                                            options:MTLResourceStorageModePrivate];
        }
        if ((surface && laplacian_buffer == nil) || s.factors == nil ||
            s.filter_surface_smooth_factors_pipeline == nil)
        {
          [encoder endEncoding];
          return false;
        }
      }
      [encoder setBuffer:s.scratch offset:0 atIndex:6];
      [encoder setBuffer:faces_buffer offset:faces_offset atIndex:9];
      [encoder setBuffer:corners_buffer offset:corners_offset atIndex:10];
      [encoder setBuffer:map_offsets_buffer offset:map_offsets_offset atIndex:11];
      [encoder setBuffer:map_buffer offset:map_offset atIndex:12];
      [encoder setBuffer:hide_poly_buffer offset:hide_poly_offset atIndex:13];
      if (sharpen) {
        [encoder setBuffer:sharpen_buffer offset:sharpen_offset atIndex:14];
        [encoder setBuffer:details_buffer offset:details_offset atIndex:15];
      }
      else {
        [encoder setBuffer:s.orig_positions offset:0 atIndex:14];
      }
      if (relax) {
        /* The factors (as Surface Smooth's: hide, mask, strength, clamped to 0..1), all moves from
         * the positions before the step (stock reads neighbors other threads are moving), applied. */
        [encoder setBuffer:normals_buffer offset:normals_offset atIndex:1];
        [encoder setBuffer:face_sets_buffer offset:face_sets_offset atIndex:20];
        [encoder setBuffer:s.factors offset:0 atIndex:21];
        for (id<MTLComputePipelineState> step : {s.filter_surface_smooth_factors_pipeline,
                                                 s.filter_relax_pipeline,
                                                 s.apply_pipeline})
        {
          [encoder setComputePipelineState:step];
          [encoder dispatchThreadgroups:groups
                  threadsPerThreadgroup:MTLSizeMake(group_threads(step), 1, 1)];
        }
      }
      else if (surface) {
        /* #calc_surface_smooth_filter: the factors; the Laplacian displacements (into the filter
         * cache's array) and the moves, all from the positions before the step (stock reads
         * neighbors other threads are moving), applied; the displacement moves (from the new
         * Laplacian displacements), applied. */
        [encoder setBuffer:laplacian_buffer offset:laplacian_offset atIndex:19];
        [encoder setBuffer:s.factors offset:0 atIndex:21];
        for (id<MTLComputePipelineState> step : {s.filter_surface_smooth_factors_pipeline,
                                                 s.surface_smooth_laplacian_pipeline,
                                                 s.apply_pipeline,
                                                 s.surface_smooth_displace_pipeline,
                                                 s.apply_pipeline})
        {
          [encoder setComputePipelineState:step];
          [encoder dispatchThreadgroups:groups
                  threadsPerThreadgroup:MTLSizeMake(group_threads(step), 1, 1)];
        }
      }
      else {
        /* All moves from the positions before the step (the CPU reads neighbors other threads are
         * moving: stock Blender's race), then applied. */
        id<MTLComputePipelineState> step_pipeline = sharpen ? s.filter_sharpen_pipeline :
                                                              s.filter_smooth_pipeline;
        [encoder setComputePipelineState:step_pipeline];
        [encoder dispatchThreadgroups:groups
                threadsPerThreadgroup:MTLSizeMake(group_threads(step_pipeline), 1, 1)];
        [encoder setComputePipelineState:s.apply_pipeline];
        [encoder dispatchThreadgroups:groups
                threadsPerThreadgroup:MTLSizeMake(group_threads(s.apply_pipeline), 1, 1)];
      }
    }
    else {
      size_t details_offset = 0;
      id<MTLBuffer> details_buffer = kind == MeshFilterKind::EnhanceDetails ?
                                         wrap(s,
                                              filter_cache->detail_directions.as_span(),
                                              details_offset) :
                                         positions_buffer;
      if (details_buffer == nil) {
        [encoder endEncoding];
        return false;
      }
      [encoder setBuffer:details_buffer offset:details_offset atIndex:15];
      [encoder setBuffer:s.orig_positions offset:0 atIndex:9];
      [encoder setBuffer:s.orig_normals offset:0 atIndex:10];
      [encoder setComputePipelineState:s.filter_pipeline];
      [encoder dispatchThreadgroups:groups
              threadsPerThreadgroup:MTLSizeMake(group_threads(s.filter_pipeline), 1, 1)];
    }
    [encoder setBuffer:bounds_buffer offset:0 atIndex:6];
    [encoder setComputePipelineState:s.bounds_pipeline];
    [encoder dispatchThreadgroups:groups
            threadsPerThreadgroup:MTLSizeMake(group_threads(s.bounds_pipeline), 1, 1)];
    [encoder endEncoding];
    if (ELEM(kind,
             MeshFilterKind::Sharpen,
             MeshFilterKind::SurfaceSmooth,
             MeshFilterKind::EnhanceDetails,
             MeshFilterKind::Relax,
             MeshFilterKind::RelaxFaceSets) &&
        bke::sculpt_timing::enabled())
    {
      /* The checker's `gpu_filters` (as the multires filters count theirs). Only the filters new
       * on 11-22 for now: the other dense filters were never counted, and existing check cases
       * name their counts. */
      bke::sculpt_timing::g_totals.gpu_filter_steps++;
    }
    if (s.filter_batch && !verify_sharpen) {
      /* Returned before the GPU is done: the next iteration goes behind it, and the batch's end
       * (#mesh_filter_batch) waits and sets the nodes' bounds (#wait_pending). Until then the
       * positions and the bounds aren't current. */
      [command_buffer commit];
      s.pending.command_buffer = command_buffer;
      s.pending.mask = false;
      s.pending.pbvh = &pbvh;
      s.pending.object = &object;
      s.pending.task_nodes = std::move(task_nodes);
      s.pending.results = bounds_buffer;
      s.pending_filter = filter_cache;
      return true;
    }
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
    /* Counts the dab too. */
    finish_dab(false, nodes, task_nodes, bounds_buffer, &object);
    if (verify_sharpen && kind == MeshFilterKind::Sharpen) {
      filter::sharit::sharpen_verify_mesh(object, *filter_cache, strength, node_mask, verify_before);
    }
    else if (verify_sharpen && relax_kind) {
      filter::sharit::relax_verify_mesh(object,
                                        strength,
                                        node_mask,
                                        verify_before,
                                        verify_normals,
                                        kind == MeshFilterKind::RelaxFaceSets,
                                        params.relax_face_sets != 0);
    }
    else if (verify_sharpen) {
      filter::sharit::surface_smooth_verify_mesh(
          object, *filter_cache, strength, node_mask, verify_before, verify_laplacian_before);
    }
  }
  return true;
}

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

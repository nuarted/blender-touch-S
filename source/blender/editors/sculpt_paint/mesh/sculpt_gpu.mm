/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: sculpting on the GPU, Metal side (see `sculpt_gpu.hh`). Compiled with ARC.
 *
 * One device, queue and set of compute pipelines serve sculpting; the kernels are compiled once
 * from the source below with Metal's safe (IEEE) math, so they compute what the CPU computes.
 * Blender's grid arrays are wrapped where they are: an array of hundreds of megabytes comes from
 * the system's large allocations, whole pages, so the pages around it form a Metal buffer and the
 * array starts at an offset in it. If Metal refuses the memory, the brush runs on the CPU.
 *
 * A dab's work is laid out by tiles (#bke::pbvh::GRID_TILE): one threadgroup a tile, one thread a
 * vertex (9 by 9 threads: a tile's own 8 by 8 vertices, and the grid's last row and column in the
 * last tiles).
 */

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

#include <mach/mach.h>
#include <mach/vm_page_size.h>

#include <atomic>
#include <chrono>
#include <limits>
#include <mutex>
#include <optional>

#include "BLI_bit_group_vector.hh"
#include "BLI_bit_span_ops.hh"
#include "BLI_function_ref.hh"
#include "BLI_index_mask.hh"
#include "BLI_map.hh"
#include "BLI_math_geom_c.hh"
#include "BLI_math_matrix.hh"
#include "BLI_math_quaternion.hh"
#include "BLI_math_vector.hh"
#include "BLI_task.hh"

#include "DNA_brush_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_view3d_types.h"

#include "BKE_brush.hh"
#include "BKE_colortools.hh"
#include "BKE_kelvinlet.h"
#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_sharit_damage.hh"
#include "BKE_sculpt_timing.hh"
#include "BKE_subdiv_ccg.hh"

#include "editors/sculpt_paint/mesh/mesh_brush_common.hh"
#include "editors/sculpt_paint/mesh/sculpt_automask.hh"
#include "editors/sculpt_paint/mesh/sculpt_intern.hh"

#include "sculpt_gpu.hh"
#include "sculpt_gpu_pose.hh"
#include "sculpt_pose.hh"
#include "sculpt_gpu_texture.hh"
#include "sculpt_gpu_texture_msl.hh"
#include "sculpt_gpu_warm.hh"

#include "BLI_sharit_dev_switch.hh"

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
  int grid_size;
  int grid_area;
  int tiles;
  int use_mask;
  int lut_size;
  float strength;
  /* Clay Strips: the strip's space (#calc_local_positions), its columns. */
  float mat[12];
  float roundness;
  float plane_trim;
  int use_plane_trim;
  /* Grab: silhouette. */
  float test_dir[3];
  int silhouette;
  /* What the offset pass does with a vertex's factor (#OffsetMode); the plane (Clay); the Plane
   * brush's height and depth. */
  int mode;
  float plane[4];
  float height;
  float depth;
  /* Snake Hook: the pinch (0: none), the projection's -1 / squared length of the grab delta (0:
   * none), the rake rotation (its axis and the angle's half at factor 1; use_rake 0: none). */
  float pinch;
  float project_inv;
  int use_pinch;
  int use_rake;
  float rake_axis[3];
  float rake_half_angle;
  /* Multiplane Scrape: the second plane (the first in `plane`), whether vertices behind their
   * plane get nothing, the plane trim's limit of the squared move (with `use_plane_trim`). */
  float plane2[4];
  int use_side_filter;
  float trim_limit_sq;
  /* Elastic Deform: #KelvinletParams (a, b, c, f, the three scaled radii), the grab types' scale
   * (strength times 20), the type (#eBrushElasticDeformType). */
  float kelvinlet[8];
  int elastic_type;
  /* Auto-masking: the factors of the dab's vertices (by grid vertex) in buffer 10. */
  int use_automask;
  /* Draw's offset from the GPU's own area sample (buffer 11, floats 4 to 6; #grids_area_normal). */
  int offset_from_gpu;
  /* The brush texture (#texture_params, `sculpt_gpu_texture.hh`); its pixels in buffer 18. */
  TextureParams tex;
};

constexpr int CURVE_LUT_SIZE = 1024;
/** Dabs reaching fewer tiles than this run on the CPU: a GPU round trip costs about 0.4 ms
 * (measured at level 10), the CPU does a few hundred tiles in less. */
constexpr int64_t GPU_MIN_TILES = 384;
/** Threads (vertices) of a tile's threadgroup. */
constexpr int TILE_THREADS = 81;
/** Smooth computes moves into a scratch buffer, then applies them: this many tiles at a time
 * (about 32 MB of scratch). */
constexpr int64_t SMOOTH_CHUNK_TILES = 32768;

const char *kernel_source = R"MSL(
#include <metal_stdlib>
using namespace metal;
#pragma METAL fp contract(off)

struct Params {
  float location[3];
  float radius;
  float offset[3];
  float hardness;
  float view_normal[3];
  int front_face;
  int curve_preset;
  int grid_size;
  int grid_area;
  int tiles;
  int use_mask;
  int lut_size;
  float strength;
  /* Clay Strips: the strip's space (#calc_local_positions), its columns. */
  float mat[12];
  float roundness;
  float plane_trim;
  int use_plane_trim;
  /* Grab: silhouette. */
  float test_dir[3];
  int silhouette;
  /* What the offset pass does with a vertex's factor (#OffsetMode); the plane (Clay); the Plane
   * brush's height and depth. */
  int mode;
  float plane[4];
  float height;
  float depth;
  /* Snake Hook: the pinch (0: none), the projection's -1 / squared length of the grab delta (0:
   * none), the rake rotation (its axis and the angle's half at factor 1; use_rake 0: none). */
  float pinch;
  float project_inv;
  int use_pinch;
  int use_rake;
  float rake_axis[3];
  float rake_half_angle;
  /* Multiplane Scrape: the second plane (the first in `plane`), whether vertices behind their
   * plane get nothing, the plane trim's limit of the squared move (with `use_plane_trim`). */
  float plane2[4];
  int use_side_filter;
  float trim_limit_sq;
  /* Elastic Deform: #KelvinletParams (a, b, c, f, the three scaled radii), the grab types' scale
   * (strength times 20), the type (#eBrushElasticDeformType). */
  float kelvinlet[8];
  int elastic_type;
  /* Auto-masking: the factors of the dab's vertices (by grid vertex) in buffer 10. */
  int use_automask;
  /* Draw's offset from the GPU's own area sample (buffer 11, floats 4 to 6; #grids_area_normal). */
  int offset_from_gpu;
  /* The brush texture (#sculpt_texture_value); its pixels in buffer 18. */
  SculptTexParams tex;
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

/* The tile's vertex for this thread, or false when the thread has none (outside the tile). */
static bool tile_vertex(constant Params &p, const uint2 tile, const uint3 local, thread int &x,
                        thread int &y, thread uint &vert)
{
  const int tx = int(tile.y & 0xffffu);
  const int ty = int(tile.y >> 16);
  const int x0 = tx * 8, y0 = ty * 8;
  const int x1 = tx == p.tiles - 1 ? p.grid_size : x0 + 8;
  const int y1 = ty == p.tiles - 1 ? p.grid_size : y0 + 8;
  x = x0 + int(local.x);
  y = y0 + int(local.y);
  if (x >= x1 || y >= y1) {
    return false;
  }
  vert = tile.x * uint(p.grid_area) + uint(y * p.grid_size + x);
  return true;
}

static float3 load3(device const float *array, const uint i)
{
  return float3(array[i * 3], array[i * 3 + 1], array[i * 3 + 2]);
}

/* What #calc_factors_common_grids computes for a vertex (without auto-masking and textures,
 * which stay on the CPU). */
static float brush_factor(constant Params &p, const float3 position, const uint vert,
                          device const float *normals, device const float *masks,
                          constant float *lut, device const float *automask,
                          device const uchar *tex_pixels)
{
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.front_face != 0) {
    const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
    factor *= max(dot(view_normal, load3(normals, vert)), 0.0f);
  }
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  const float3 delta = location - position;
  float distance = sqrt(dot(delta, delta));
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
  /* #auto_mask::calc_grids_factors, after the curve. */
  if (p.use_automask != 0) {
    factor *= automask[vert];
  }
  /* #calc_brush_texture_factors (the current position). */
  if (p.tex.enabled != 0 && factor != 0.0f) {
    factor *= sculpt_texture_value(p.tex, tex_pixels, position);
  }
  return factor;
}

/* Draw: each vertex moves by the offset times its factor. */
kernel void grids_offset(device const float *gpu_result [[buffer(11)]],
                         device float *positions [[buffer(0)]],
                         device const float *normals [[buffer(1)]],
                         device const float *masks [[buffer(2)]],
                         device const uint2 *tiles [[buffer(3)]],
                         constant Params &p [[buffer(4)]],
                         constant float *lut [[buffer(5)]],
                         device const float *automask [[buffer(10)]],
                         device const uchar *tex_pixels [[buffer(18)]],
                         uint3 group [[threadgroup_position_in_grid]],
                         uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  const float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels);
  if (factor == 0.0f) {
    return;
  }
  const float3 offset = p.offset_from_gpu != 0 ?
                            float3(gpu_result[4], gpu_result[5], gpu_result[6]) :
                            float3(p.offset[0], p.offset[1], p.offset[2]);
  float3 translation;
  if (p.mode == 1) {
    /* Inflate: the normal, scaled by the offset per axis, by the factor. */
    translation = load3(normals, vert) * offset * factor;
  }
  else if (p.mode == 2) {
    /* Clay: toward the plane (#closest_to_plane_normalized_v3), by strength, by the factor. */
    const float3 plane_normal = float3(p.plane[0], p.plane[1], p.plane[2]);
    const float side = position.x * p.plane[0] + position.y * p.plane[1] +
                       position.z * p.plane[2] + p.plane[3];
    translation = plane_normal * -side;
    translation = translation * p.strength;
    translation = translation * factor;
  }
  else if (p.mode == 3) {
    /* Crease and Blob (`crease.cc`): toward the brush's center by the factor and strength, kept in
     * the plane of the sculpt normal (#project_translations: the normal in the plane's first three
     * values, -1 / its squared length in the fourth, 0 when it is too short), then the offset by
     * the factor. */
    const float3 location = float3(p.location[0], p.location[1], p.location[2]);
    const float3 normal = float3(p.plane[0], p.plane[1], p.plane[2]);
    translation = location - position;
    translation = translation * factor;
    translation = translation * p.strength;
    const float d = translation.x * normal.x + translation.y * normal.y + translation.z * normal.z;
    translation += normal * d * p.plane[3];
    translation += offset * factor;
  }
  else if (p.mode == 4) {
    /* Pinch (`pinch.cc`): toward the brush's center along the stroke's x and z axes (in the first
     * two columns of `mat`), by the factor times the strength. */
    const float3 location = float3(p.location[0], p.location[1], p.location[2]);
    const float3 stroke_x = float3(p.mat[0], p.mat[1], p.mat[2]);
    const float3 stroke_z = float3(p.mat[3], p.mat[4], p.mat[5]);
    const float3 disp = location - position;
    const float3 x_disp = stroke_x * (disp.x * stroke_x.x + disp.y * stroke_x.y + disp.z * stroke_x.z);
    const float3 z_disp = stroke_z * (disp.x * stroke_z.x + disp.y * stroke_z.y + disp.z * stroke_z.z);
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
  else {
    translation = offset * factor;
  }
  positions[vert * 3] = position.x + translation.x;
  positions[vert * 3 + 1] = position.y + translation.y;
  positions[vert * 3 + 2] = position.z + translation.z;
}

/* Smooth, inner vertices (not on a grid edge): the move toward the average of the four
 * neighbors (#neighbor_coords_inner_get, summed in its order, as #calc_grids_sparse does), into
 * the scratch buffer. Vertices on grid edges get none here (the CPU does those). */
kernel void grids_smooth(device const float *positions [[buffer(0)]],
                         device const float *normals [[buffer(1)]],
                         device const float *masks [[buffer(2)]],
                         device const uint2 *tiles [[buffer(3)]],
                         constant Params &p [[buffer(4)]],
                         constant float *lut [[buffer(5)]],
                         device float *moves [[buffer(6)]],
                         device const float *automask [[buffer(10)]],
                         device const uchar *tex_pixels [[buffer(18)]],
                         uint3 group [[threadgroup_position_in_grid]],
                         uint3 local [[thread_position_in_threadgroup]],
                         uint index [[thread_index_in_threadgroup]])
{
  device float *move = moves + (group.x * 81u + index) * 3u;
  move[0] = move[1] = move[2] = 0.0f;
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  if (x == 0 || y == 0 || x == p.grid_size - 1 || y == p.grid_size - 1) {
    return;
  }
  const float3 position = load3(positions, vert);
  const float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels) * p.strength;
  if (factor == 0.0f) {
    return;
  }
  const uint row = uint(p.grid_size);
  float3 average = float3(0.0f);
  average += load3(positions, vert - row) * 0.25f;
  average += load3(positions, vert + row) * 0.25f;
  average += load3(positions, vert - 1u) * 0.25f;
  average += load3(positions, vert + 1u) * 0.25f;
  const float3 translation = (average - position) * factor;
  move[0] = translation.x;
  move[1] = translation.y;
  move[2] = translation.z;
}

/* The moves of #grids_smooth, applied. */
kernel void grids_apply_moves(device float *positions [[buffer(0)]],
                              device const uint2 *tiles [[buffer(3)]],
                              constant Params &p [[buffer(4)]],
                              device const float *moves [[buffer(6)]],
                              uint3 group [[threadgroup_position_in_grid]],
                              uint3 local [[thread_position_in_threadgroup]],
                              uint index [[thread_index_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  device const float *move = moves + (group.x * 81u + index) * 3u;
  if (move[0] == 0.0f && move[1] == 0.0f && move[2] == 0.0f) {
    return;
  }
  positions[vert * 3] += move[0];
  positions[vert * 3 + 1] += move[1];
  positions[vert * 3 + 2] += move[2];
}

/* Moves computed on the CPU (Smooth's grid-edge band), added: `count` grid vertices in
 * `verts`, their moves in `moves` (3 floats each). */
kernel void grids_add_moves(device float *positions [[buffer(0)]],
                            device const uint *verts [[buffer(6)]],
                            device const float *moves [[buffer(7)]],
                            constant uint &count [[buffer(8)]],
                            uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint vert = verts[i];
  positions[vert * 3] += moves[i * 3];
  positions[vert * 3 + 1] += moves[i * 3 + 1];
  positions[vert * 3 + 2] += moves[i * 3 + 2];
}

/* Smooth's grid-edge band (#calc_grids_sparse in `smooth.cc`): `count` grid vertices in `verts`,
 * each toward the average of its neighbors (`nbrs[nbr_first[i] .. nbr_first[i + 1]]`, in the
 * CPU's order, each times the reciprocal of their number) by its brush factor times the strength;
 * the moves into `moves` (3 floats each; #grids_add_moves applies them after the inner moves). */
kernel void grids_smooth_band(device const float *positions [[buffer(0)]],
                              device const float *normals [[buffer(1)]],
                              device const float *masks [[buffer(2)]],
                              constant Params &p [[buffer(4)]],
                              constant float *lut [[buffer(5)]],
                              device const uint *verts [[buffer(6)]],
                              device float *moves [[buffer(7)]],
                              constant uint &count [[buffer(8)]],
                              device const uint *nbr_first [[buffer(9)]],
                              device const float *automask [[buffer(10)]],
                              device const uint *nbrs [[buffer(17)]],
                              device const uchar *tex_pixels [[buffer(18)]],
                              uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  device float *move = moves + i * 3u;
  move[0] = move[1] = move[2] = 0.0f;
  const uint vert = verts[i];
  const float3 position = load3(positions, vert);
  const float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels) * p.strength;
  if (factor == 0.0f) {
    return;
  }
  const uint first = nbr_first[i], end = nbr_first[i + 1u];
  if (end == first) {
    return;
  }
  const float weight = precise::divide(1.0f, float(end - first));
  float3 average = float3(0.0f);
  for (uint n = first; n < end; n++) {
    average += load3(positions, nbrs[n]) * weight;
  }
  const float3 translation = (average - position) * factor;
  move[0] = translation.x;
  move[1] = translation.y;
  move[2] = translation.z;
}

/* Grab (`grab.cc`): the factor measured at the original position (the node's undo copy, where a
 * task's grid is the grid's place in the node), the move added to the current position. */
kernel void grids_grab(device float *positions [[buffer(0)]],
                       device const float *orig_normals [[buffer(1)]],
                       device const float *masks [[buffer(2)]],
                       device const uint2 *tiles [[buffer(3)]],
                       constant Params &p [[buffer(4)]],
                       constant float *lut [[buffer(5)]],
                       device const float *orig_positions [[buffer(6)]],
                       device const int *node_grids [[buffer(7)]],
                       device const float *automask [[buffer(10)]],
                       device const uchar *tex_pixels [[buffer(18)]],
                       uint3 group [[threadgroup_position_in_grid]],
                       uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint orig_vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, orig_vert)) {
    return;
  }
  const uint vert = uint(node_grids[tile.x]) * uint(p.grid_area) + uint(y * p.grid_size + x);
  const float3 orig_position = load3(orig_positions, orig_vert);
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  float3 normal = float3(0.0f);
  if (p.front_face != 0 || p.silhouette != 0) {
    normal = load3(orig_normals, orig_vert);
  }
  if (p.front_face != 0) {
    const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
    factor *= max(dot(view_normal, normal), 0.0f);
  }
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  const float3 delta = location - orig_position;
  float distance = sqrt(dot(delta, delta));
  const float radius = p.radius;
  if (distance >= radius) {
    return;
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
    return;
  }
  factor *= curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
  if (p.use_automask != 0) {
    factor *= automask[vert];
  }
  /* #calc_brush_texture_factors (the original position, as the CPU's orig-data factors). */
  if (p.tex.enabled != 0 && factor != 0.0f) {
    factor *= sculpt_texture_value(p.tex, tex_pixels, orig_position);
  }
  if (p.silhouette != 0) {
    factor *= max(dot(float3(p.test_dir[0], p.test_dir[1], p.test_dir[2]), normal), 0.0f);
  }
  if (factor == 0.0f) {
    return;
  }
  if (p.mode == 1) {
    /* Rotate (`rotate.cc`): the original position turned around the brush's location, about the
     * axis in `plane`, by the angle (in `strength`) times the factor (#math::from_rotation of an
     * axis angle, #math::transform_point), the move added. */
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
    return;
  }
  positions[vert * 3] += p.offset[0] * factor;
  positions[vert * 3 + 1] += p.offset[1] * factor;
  positions[vert * 3 + 2] += p.offset[2] * factor;
}

/* Layer (`layer.cc`, #calc_layer): the factor measured at the original position (front faces from
 * the current normals), the vertex's displacement factor raised (or, in mode 1, reset toward 0)
 * and clamped by the mask, then the vertex moved toward its original position raised along its
 * original normal by the brush's height times the displacement, by the factor. */
kernel void grids_layer(device float *positions [[buffer(0)]],
                        device const float *orig_normals [[buffer(1)]],
                        device const float *masks [[buffer(2)]],
                        device const uint2 *tiles [[buffer(3)]],
                        constant Params &p [[buffer(4)]],
                        constant float *lut [[buffer(5)]],
                        device const float *orig_positions [[buffer(6)]],
                        device const int *node_grids [[buffer(7)]],
                        device const float *normals [[buffer(8)]],
                        device float *displacements [[buffer(9)]],
                        device const float *automask [[buffer(10)]],
                        device const uchar *tex_pixels [[buffer(18)]],
                        uint3 group [[threadgroup_position_in_grid]],
                        uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint orig_vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, orig_vert)) {
    return;
  }
  const uint vert = uint(node_grids[tile.x]) * uint(p.grid_area) + uint(y * p.grid_size + x);
  const float3 orig_position = load3(orig_positions, orig_vert);
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.front_face != 0) {
    const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
    factor *= max(dot(view_normal, load3(normals, vert)), 0.0f);
  }
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  const float3 delta = location - orig_position;
  float distance = sqrt(dot(delta, delta));
  const float radius = p.radius;
  if (distance >= radius) {
    return;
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
    return;
  }
  factor *= curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
  if (p.use_automask != 0) {
    factor *= automask[vert];
  }
  /* #calc_brush_texture_factors (the current position, as `layer.cc`). */
  if (p.tex.enabled != 0 && factor != 0.0f) {
    factor *= sculpt_texture_value(p.tex, tex_pixels, load3(positions, vert));
  }
  if (factor == 0.0f) {
    return;
  }
  /* #offset_displacement_factors or #reset_displacement_factors, #clamp_displacement_factors. */
  float d = displacements[vert];
  if (p.mode == 1) {
    d += fabs(factor * p.strength * d) * (d > 0.0f ? -1.0f : 1.0f);
  }
  else {
    d += factor * p.strength * (1.05f - fabs(d));
  }
  const float clamp_mask = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  d = d < -clamp_mask ? -clamp_mask : (clamp_mask < d ? clamp_mask : d);
  displacements[vert] = d;
  /* #calc_translations. */
  const float3 offset = load3(orig_normals, orig_vert) * p.height * d;
  const float3 position = load3(positions, vert);
  float3 translation = orig_position + offset - position;
  translation = translation * factor;
  positions[vert * 3] = position.x + translation.x;
  positions[vert * 3 + 1] = position.y + translation.y;
  positions[vert * 3 + 2] = position.z + translation.z;
}

/* Snake Hook (`snake_hook.cc`, #calc_grids without the elastic mode): the grab delta (in `offset`)
 * by the factor and strength, the pinch and the rake rotation. With the rake, vertices with no
 * factor get its move too (the CPU's rounding), as on the CPU. */
kernel void grids_snake_hook(device float *positions [[buffer(0)]],
                             device const float *normals [[buffer(1)]],
                             device const float *masks [[buffer(2)]],
                             device const uint2 *tiles [[buffer(3)]],
                             constant Params &p [[buffer(4)]],
                             constant float *lut [[buffer(5)]],
                             device const float *automask [[buffer(10)]],
                             device const uchar *tex_pixels [[buffer(18)]],
                             uint3 group [[threadgroup_position_in_grid]],
                             uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  const float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels) * p.strength;
  if (factor == 0.0f && p.use_rake == 0) {
    return;
  }
  const float3 grab_delta = float3(p.offset[0], p.offset[1], p.offset[2]);
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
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
  positions[vert * 3] = position.x + translation.x;
  positions[vert * 3 + 1] = position.y + translation.y;
  positions[vert * 3 + 2] = position.z + translation.z;
}

/* #math::normalize: zero for a vector too short. */
static float3 normalize_or_zero(const float3 v)
{
  const float len_sq = v.x * v.x + v.y * v.y + v.z * v.z;
  if (len_sq > 1.0e-35f) {
    return v / sqrt(len_sq);
  }
  return float3(0.0f);
}

/* #add_neighbor_influence in `topology_slide.cc`. */
static void slide_neighbor(const float3 position, const float3 dir, const float3 neighbor,
                           thread float3 &translation)
{
  const float3 disp = neighbor - position;
  const float3 neighbor_dir = normalize_or_zero(disp);
  if (dir.x * neighbor_dir.x + dir.y * neighbor_dir.y + dir.z * neighbor_dir.z > 0.0f) {
    translation += neighbor_dir * (dir.x * disp.x + dir.y * disp.y + dir.z * disp.z);
  }
}

/* Relax Slide's slide (`topology_slide.cc`, #calc_grids), inner vertices (not on a grid edge):
 * the factor measured at the original position (as Grab), the direction (mode 0: the stroke's, in
 * `offset`; 1: toward the brush's center; 2: away from it), the neighbors' pull along it (in
 * #neighbor_coords_inner_get's order), into the scratch buffer. */
kernel void grids_slide(device const float *positions [[buffer(0)]],
                        device const float *orig_normals [[buffer(1)]],
                        device const float *masks [[buffer(2)]],
                        device const uint2 *tiles [[buffer(3)]],
                        constant Params &p [[buffer(4)]],
                        constant float *lut [[buffer(5)]],
                        device const float *orig_positions [[buffer(6)]],
                        device const int *node_grids [[buffer(7)]],
                        device float *moves [[buffer(9)]],
                        uint3 group [[threadgroup_position_in_grid]],
                        uint3 local [[thread_position_in_threadgroup]],
                        uint index [[thread_index_in_threadgroup]])
{
  device float *move = moves + (group.x * 81u + index) * 3u;
  move[0] = move[1] = move[2] = 0.0f;
  int x, y;
  uint orig_vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, orig_vert)) {
    return;
  }
  if (x == 0 || y == 0 || x == p.grid_size - 1 || y == p.grid_size - 1) {
    return;
  }
  const uint vert = uint(node_grids[tile.x]) * uint(p.grid_area) + uint(y * p.grid_size + x);
  const float3 orig_position = load3(orig_positions, orig_vert);
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  const float3 delta = location - orig_position;
  float distance = sqrt(dot(delta, delta));
  const float radius = p.radius;
  if (distance >= radius) {
    return;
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
    return;
  }
  factor *= curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
  factor *= p.strength;
  if (factor == 0.0f) {
    return;
  }
  const float3 position = load3(positions, vert);
  float3 dir;
  if (p.mode == 1) {
    dir = normalize_or_zero(location - position);
  }
  else if (p.mode == 2) {
    dir = normalize_or_zero(position - location);
  }
  else {
    dir = float3(p.offset[0], p.offset[1], p.offset[2]);
  }
  const uint row = uint(p.grid_size);
  float3 translation = float3(0.0f);
  slide_neighbor(position, dir, load3(positions, vert - row), translation);
  slide_neighbor(position, dir, load3(positions, vert + row), translation);
  slide_neighbor(position, dir, load3(positions, vert - 1u), translation);
  slide_neighbor(position, dir, load3(positions, vert + 1u), translation);
  translation = translation * factor;
  move[0] = translation.x;
  move[1] = translation.y;
  move[2] = translation.z;
}

/* Multiplane Scrape (`multiplane_scrape.cc`, #calc_grids): each vertex to the closest point on the
 * plane of its side of the stroke (in the brush's space, `mat`), the factor from its distance in
 * that space with the y axis stretched. */
kernel void grids_multiplane(device float *positions [[buffer(0)]],
                             device const float *normals [[buffer(1)]],
                             device const float *masks [[buffer(2)]],
                             device const uint2 *tiles [[buffer(3)]],
                             constant Params &p [[buffer(4)]],
                             constant float *lut [[buffer(5)]],
                             device const float *automask [[buffer(10)]],
                             uint3 group [[threadgroup_position_in_grid]],
                             uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.front_face != 0) {
    const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
    factor *= max(dot(view_normal, load3(normals, vert)), 0.0f);
  }
  /* #auto_mask::calc_grids_factors comes before the distances here. */
  if (p.use_automask != 0) {
    factor *= automask[vert];
  }
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  const float3 delta = location - position;
  const float radius = p.radius;
  if (sqrt(dot(delta, delta)) >= radius) {
    return;
  }
  /* #math::transform_point. */
  float3 local_position = float3(p.mat[0], p.mat[1], p.mat[2]) * position.x;
  local_position += float3(p.mat[3], p.mat[4], p.mat[5]) * position.y;
  local_position += float3(p.mat[6], p.mat[7], p.mat[8]) * position.z;
  local_position += float3(p.mat[9], p.mat[10], p.mat[11]);
  const bool second = local_position.x <= 0.0f;
  const float4 plane = second ? float4(p.plane2[0], p.plane2[1], p.plane2[2], p.plane2[3]) :
                                float4(p.plane[0], p.plane[1], p.plane[2], p.plane[3]);
  const float side = position.x * plane.x + position.y * plane.y + position.z * plane.z + plane.w;
  if (p.use_side_filter != 0 && side <= 0.0f) {
    factor = 0.0f;
  }
  /* #calc_distances. */
  const float3 stretched = float3(local_position.x, local_position.y * 2.0f, local_position.z);
  float distance = sqrt(stretched.x * stretched.x + stretched.y * stretched.y +
                        stretched.z * stretched.z);
  if (distance >= radius) {
    return;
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
    return;
  }
  factor *= curve_factor(p.curve_preset, distance, radius, lut, p.lut_size);
  /* #calc_translations: #closest_to_plane_normalized_v3. */
  const float3 closest = float3(position.x + plane.x * -side,
                                position.y + plane.y * -side,
                                position.z + plane.z * -side);
  float3 translation = closest - position;
  if (p.use_plane_trim != 0 &&
      translation.x * translation.x + translation.y * translation.y +
              translation.z * translation.z >
          p.trim_limit_sq)
  {
    factor = 0.0f;
  }
  factor *= p.strength;
  if (factor == 0.0f) {
    return;
  }
  translation = translation * factor;
  positions[vert * 3] = position.x + translation.x;
  positions[vert * 3 + 1] = position.y + translation.y;
  positions[vert * 3 + 2] = position.z + translation.z;
}

/* `kelvinlet.cc`: Formula (6) for one scaled radius. */
static float kelvinlet_grab_term(constant Params &p, const float radius, const int i)
{
  const float a = p.kelvinlet[0], b = p.kelvinlet[1];
  const float radius_scaled = p.kelvinlet[4 + i];
  const float radius_e = sqrt(radius * radius + radius_scaled * radius_scaled);
  const float radius_e3 = (radius_e * radius_e) * radius_e;
  return ((a - b) / radius_e) + ((b * (radius * radius)) / radius_e3) +
         ((a * (radius_scaled * radius_scaled)) / (2.0f * radius_e3));
}

/* #kelvinlet_scale (twist false) and #kelvinlet_twist. */
static float3 kelvinlet_scale_twist(constant Params &p, const float3 vertex_co, const float3 location,
                                    const float3 normal, const bool twist)
{
  const float a = p.kelvinlet[0], b = p.kelvinlet[1], c = p.kelvinlet[2], f = p.kelvinlet[3];
  const float rs0 = p.kelvinlet[4];
  const float3 radius_vertex = vertex_co - location;
  const float radius = sqrt(radius_vertex.x * radius_vertex.x + radius_vertex.y * radius_vertex.y +
                            radius_vertex.z * radius_vertex.z);
  const float radius_e = sqrt(radius * radius + rs0 * rs0);
  const float radius_e2 = radius_e * radius_e;
  const float radius_e3 = radius_e2 * radius_e;
  const float radius_e5 = (radius_e2 * radius_e2) * radius_e;
  const float u = (twist ? -a : (2.0f * b - a)) * (1.0f / radius_e3) +
                  ((3.0f * (rs0 * rs0)) / (2.0f * radius_e5));
  const float fade = u * c;
  if (twist) {
    const float3 q_r = float3(normal.y * radius_vertex.z - normal.z * radius_vertex.y,
                              normal.z * radius_vertex.x - normal.x * radius_vertex.z,
                              normal.x * radius_vertex.y - normal.y * radius_vertex.x);
    return q_r * (fade * f);
  }
  return radius_vertex * (fade * f);
}

/* #sculpt_kelvinet_integrate. */
static float3 kelvinlet_integrate(constant Params &p, const float3 vertex_co, const float3 location,
                                  const float3 normal, const bool twist)
{
  const float3 k0 = kelvinlet_scale_twist(p, vertex_co, location, normal, twist);
  const float3 k1 = kelvinlet_scale_twist(p, vertex_co + k0 * 0.5f, location, normal, twist);
  const float3 k2 = kelvinlet_scale_twist(p, vertex_co + k1 * 0.5f, location, normal, twist);
  const float3 k3 = kelvinlet_scale_twist(p, (vertex_co + k2) - location, location, normal, twist);
  float3 r = k0;
  r += k1 * 2.0f;
  r += k2 * 2.0f;
  r += k3;
  return r * (1.0f / 6.0f);
}

/* Elastic Deform (`elastic_deform.cc`, #calc_grids): the Kelvinlet move of each vertex's original
 * position (every tile of the nodes), by its mask factor, added to the current position. The grab
 * delta is in `offset`, the sculpt normal in `plane`. */
kernel void grids_elastic(device float *positions [[buffer(0)]],
                          device const float *orig_normals [[buffer(1)]],
                          device const float *masks [[buffer(2)]],
                          device const uint2 *tiles [[buffer(3)]],
                          constant Params &p [[buffer(4)]],
                          constant float *lut [[buffer(5)]],
                          device const float *orig_positions [[buffer(6)]],
                          device const int *node_grids [[buffer(7)]],
                          device const float *automask [[buffer(10)]],
                          uint3 group [[threadgroup_position_in_grid]],
                          uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint orig_vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, orig_vert)) {
    return;
  }
  const uint vert = uint(node_grids[tile.x]) * uint(p.grid_area) + uint(y * p.grid_size + x);
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.use_automask != 0) {
    factor *= automask[vert];
  }
  if (factor == 0.0f) {
    return;
  }
  const float3 orig_position = load3(orig_positions, orig_vert);
  const float3 location = float3(p.location[0], p.location[1], p.location[2]);
  float3 translation;
  if (p.elastic_type <= 2) {
    /* #BKE_kelvinlet_grab, _biscale, _triscale, then the strength. */
    const float c = p.kelvinlet[2];
    const float3 d = orig_position - location;
    const float radius = sqrt(d.x * d.x + d.y * d.y + d.z * d.z);
    const float k0 = kelvinlet_grab_term(p, radius, 0);
    float fade;
    if (p.elastic_type == 0) {
      fade = k0 * c;
    }
    else if (p.elastic_type == 1) {
      const float k1 = kelvinlet_grab_term(p, radius, 1);
      const float u = k0 - k1;
      fade = u * c / ((1.0f / p.kelvinlet[4]) - (1.0f / p.kelvinlet[5]));
    }
    else {
      const float k1 = kelvinlet_grab_term(p, radius, 1);
      const float k2 = kelvinlet_grab_term(p, radius, 2);
      const float rs0 = p.kelvinlet[4], rs1 = p.kelvinlet[5], rs2 = p.kelvinlet[6];
      const float w0 = 1.0f;
      const float w1 = -(((rs2 * rs2) - (rs0 * rs0)) / ((rs2 * rs2) - (rs1 * rs1)));
      const float w2 = (((rs1 * rs1) - (rs0 * rs0)) / ((rs2 * rs2) - (rs1 * rs1)));
      const float u = w0 * k0 + w1 * k1 + w2 * k2;
      fade = u * c / (w0 / rs0 + w1 / rs1 + w2 / rs2);
    }
    translation = float3(p.offset[0], p.offset[1], p.offset[2]) * fade;
    translation = translation * p.kelvinlet[7];
  }
  else {
    const float3 normal = float3(p.plane[0], p.plane[1], p.plane[2]);
    translation = kelvinlet_integrate(p, orig_position, location, normal, p.elastic_type == 4);
  }
  translation = translation * factor;
  positions[vert * 3] += translation.x;
  positions[vert * 3 + 1] += translation.y;
  positions[vert * 3 + 2] += translation.z;
}

/* Multiplane Scrape's sample (`multiplane_scrape.cc`, #sample_node_surface_grids), summed by tile:
 * 16 floats a tile (the positions and the weighted normals of each side of the stroke, their
 * counts, two unused). `radius` is the sample's radius. */
kernel void grids_multiplane_sample(device const float *positions [[buffer(0)]],
                                    device const float *normals [[buffer(1)]],
                                    device const float *masks [[buffer(2)]],
                                    device const uint2 *tiles [[buffer(3)]],
                                    constant Params &p [[buffer(4)]],
                                    constant float *lut [[buffer(5)]],
                                    device float *sums [[buffer(6)]],
                                    device const float *automask [[buffer(10)]],
                                    device const uchar *tex_pixels [[buffer(18)]],
                                    uint3 group [[threadgroup_position_in_grid]],
                                    uint3 local [[thread_position_in_threadgroup]],
                                    uint index [[thread_index_in_threadgroup]],
                                    uint simd_lane [[thread_index_in_simdgroup]],
                                    uint simd_group [[simdgroup_index_in_threadgroup]])
{
  threadgroup float group_sums[4][16];
  float values[16];
  for (int i = 0; i < 16; i++) {
    values[i] = 0.0f;
  }
  int x, y;
  uint vert;
  if (tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    const float3 position = load3(positions, vert);
    const float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels);
    if (factor > 0.0f) {
      float3 local_position = float3(p.mat[0], p.mat[1], p.mat[2]) * position.x;
      local_position += float3(p.mat[3], p.mat[4], p.mat[5]) * position.y;
      local_position += float3(p.mat[6], p.mat[7], p.mat[8]) * position.z;
      local_position += float3(p.mat[9], p.mat[10], p.mat[11]);
      const int side = local_position.x <= 0.0f ? 1 : 0;
      const float3 normal = load3(normals, vert) * factor;
      values[side * 3] = position.x;
      values[side * 3 + 1] = position.y;
      values[side * 3 + 2] = position.z;
      values[6 + side * 3] = normal.x;
      values[6 + side * 3 + 1] = normal.y;
      values[6 + side * 3 + 2] = normal.z;
      values[12 + side] = 1.0f;
    }
  }
  for (int i = 0; i < 16; i++) {
    values[i] = simd_sum(values[i]);
  }
  if (simd_lane == 0) {
    for (int i = 0; i < 16; i++) {
      group_sums[simd_group][i] = values[i];
    }
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (index < 16) {
    float total = 0.0f;
    for (uint g = 0; g < (81u + 31u) / 32u; g++) {
      total += group_sums[g][index];
    }
    sums[group.x * 16 + index] = total;
  }
}

struct NormalParams {
  /* The object's matrices (3x3, by column), for #tilt_apply_to_normal. */
  float object_to_world[9];
  float world_to_object[9];
  /* The tilt's rotations (#math::rotate_direction_around_axis), angle 0 when none. */
  float axis_1[3];
  float angle_1;
  float axis_2[3];
  float angle_2;
  /* Draw's offset: the effective normal by the radius, the scale and the strength. */
  float radius;
  float scale[3];
  float bstrength;
  uint tile_count;
};

static float3 mat3_mul(constant float *m, const float3 v)
{
  float3 r = float3(m[0], m[1], m[2]) * v.x;
  r += float3(m[3], m[4], m[5]) * v.y;
  r += float3(m[6], m[7], m[8]) * v.z;
  return r;
}

/* #math::rotate_direction_around_axis. */
static float3 rotate_direction(const float3 direction, const float3 axis, const float angle)
{
  const float eps = 1.1920929e-7f;
  if (angle == 0.0f || (abs(direction.x) <= eps && abs(direction.y) <= eps && abs(direction.z) <= eps)) {
    return direction;
  }
  const float3 axis_scaled = axis * (direction.x * axis.x + direction.y * axis.y + direction.z * axis.z);
  const float3 diff = direction - axis_scaled;
  const float3 c = float3(axis.y * diff.z - axis.z * diff.y,
                          axis.z * diff.x - axis.x * diff.z,
                          axis.x * diff.y - axis.y * diff.x);
  return axis_scaled + diff * cos(angle) + c * sin(angle);
}

/* The area sample's normal from the tiles' sums of #grids_area (as #calc_area_normal: the side
 * facing the view first), then Draw's offset from it (#tilt_effective_normal_get, `draw.cc`):
 * `result` gets the normal (0..2, 3: whether there was one) and the offset (4..6). One
 * threadgroup. */
kernel void grids_area_normal(device const float *sums [[buffer(6)]],
                              constant NormalParams &np [[buffer(4)]],
                              device float *result [[buffer(11)]],
                              uint tid [[thread_index_in_threadgroup]],
                              uint lane [[thread_index_in_simdgroup]],
                              uint simd_group [[simdgroup_index_in_threadgroup]],
                              uint threads [[threads_per_threadgroup]])
{
  threadgroup float partial[32][8];
  float acc[8], comp[8];
  for (int i = 0; i < 8; i++) {
    acc[i] = 0.0f;
    comp[i] = 0.0f;
  }
  /* Compensated sums of the normals' part of each tile's 16 floats. */
  for (uint t = tid; t < np.tile_count; t += threads) {
    for (int i = 0; i < 8; i++) {
      const float v = sums[t * 16 + 8 + i] - comp[i];
      const float sum = acc[i] + v;
      comp[i] = (sum - acc[i]) - v;
      acc[i] = sum;
    }
  }
  for (int i = 0; i < 8; i++) {
    acc[i] = simd_sum(acc[i]);
  }
  if (lane == 0) {
    for (int i = 0; i < 8; i++) {
      partial[simd_group][i] = acc[i];
    }
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (tid != 0) {
    return;
  }
  float total[8];
  for (int i = 0; i < 8; i++) {
    total[i] = 0.0f;
    for (uint g = 0; g < (threads + 31u) / 32u; g++) {
      total[i] += partial[g][i];
    }
  }
  float3 normal = float3(0.0f);
  float found = 0.0f;
  for (int side = 0; side < 2 && found == 0.0f; side++) {
    const float3 n = float3(total[side * 3], total[side * 3 + 1], total[side * 3 + 2]);
    if (total[6 + side] != 0.0f && (n.x != 0.0f || n.y != 0.0f || n.z != 0.0f)) {
      normal = normalize_or_zero(n);
      found = 1.0f;
    }
  }
  /* #tilt_apply_to_normal. */
  float3 world = mat3_mul(np.object_to_world, normal);
  world = rotate_direction(world, float3(np.axis_1[0], np.axis_1[1], np.axis_1[2]), np.angle_1);
  world = rotate_direction(world, float3(np.axis_2[0], np.axis_2[1], np.axis_2[2]), np.angle_2);
  const float3 effective = normalize_or_zero(mat3_mul(np.world_to_object, world));
  float3 offset = effective * np.radius;
  offset = offset * float3(np.scale[0], np.scale[1], np.scale[2]);
  offset = offset * np.bstrength;
  result[0] = normal.x;
  result[1] = normal.y;
  result[2] = normal.z;
  result[3] = found;
  result[4] = offset.x;
  result[5] = offset.y;
  result[6] = offset.z;
}

struct StripParams {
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
  /* The displacement along the normal (#clay_strips::calc_node_mask), by the cache's scale. */
  float scale[3];
  float displace;
  /* #clay_strips::calc_local_matrix's. */
  float grab_delta[3];
  float bstrength;
  float tip_scale_x;
  int flip;
  uint tile_count;
  int pad;
};

static float3 cross3(const float3 a, const float3 b)
{
  return float3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
}

/* Clay Strips' plane from the area sample's tile sums (#calc_area_normal_and_center, the plane of
 * #calc_brush_plane, then #tilt_apply_to_normal and the displacement of
 * #clay_strips::calc_node_mask), its strip space (#clay_strips::calc_local_matrix, inverted), its
 * offset (#do_clay_strips_brush) and the strip box's bounding sphere (#local_box_sphere) for the
 * tile cull. `result`: the sculpt normal (0..2), whether there is a plane (3), the sample's center
 * (4..6), the strip space (8..19, by column as #set_mat), the offset (20..22), the sphere (24..27,
 * radius -1: none), the sample's normal (28..30). One threadgroup. */
kernel void grids_strip_plane(device const float *sums [[buffer(6)]],
                              constant StripParams &sp [[buffer(4)]],
                              device float *result [[buffer(11)]],
                              uint tid [[thread_index_in_threadgroup]],
                              uint lane [[thread_index_in_simdgroup]],
                              uint simd_group [[simdgroup_index_in_threadgroup]],
                              uint threads [[threads_per_threadgroup]])
{
  threadgroup float partial[32][16];
  float acc[16], comp[16];
  for (int i = 0; i < 16; i++) {
    acc[i] = 0.0f;
    comp[i] = 0.0f;
  }
  /* Compensated sums of the tiles' 16 floats. */
  for (uint t = tid; t < sp.tile_count; t += threads) {
    for (int i = 0; i < 16; i++) {
      const float v = sums[t * 16 + i] - comp[i];
      const float sum = acc[i] + v;
      comp[i] = (sum - acc[i]) - v;
      acc[i] = sum;
    }
  }
  for (int i = 0; i < 16; i++) {
    acc[i] = simd_sum(acc[i]);
  }
  if (lane == 0) {
    for (int i = 0; i < 16; i++) {
      partial[simd_group][i] = acc[i];
    }
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (tid != 0) {
    return;
  }
  float total[16];
  for (int i = 0; i < 16; i++) {
    total[i] = 0.0f;
    for (uint g = 0; g < (threads + 31u) / 32u; g++) {
      total[i] += partial[g][i];
    }
  }
  /* The center: the first side with positions, or the location. */
  float3 area_co = float3(sp.location[0], sp.location[1], sp.location[2]);
  for (int side = 0; side < 2; side++) {
    const float count = total[6 + side];
    if (count != 0.0f) {
      area_co = float3(total[side * 3], total[side * 3 + 1], total[side * 3 + 2]) * (1.0f / count);
      break;
    }
  }
  /* The normal: the first side's that normalizes (#normalize_v3_v3). */
  float3 area_no = float3(0.0f);
  for (int side = 0; side < 2; side++) {
    const float3 n = float3(total[8 + side * 3], total[9 + side * 3], total[10 + side * 3]);
    const float len_sq = n.x * n.x + n.y * n.y + n.z * n.z;
    if (len_sq > 1.0e-35f) {
      area_no = n * (1.0f / sqrt(len_sq));
      break;
    }
  }
  /* #tilt_apply_to_normal. */
  float3 world = mat3_mul(sp.object_to_world, area_no);
  world = rotate_direction(world, float3(sp.axis_1[0], sp.axis_1[1], sp.axis_1[2]), sp.angle_1);
  world = rotate_direction(world, float3(sp.axis_2[0], sp.axis_2[1], sp.axis_2[2]), sp.angle_2);
  const float3 normal = normalize_or_zero(mat3_mul(sp.world_to_object, world));
  float3 plane_center = normal * float3(sp.scale[0], sp.scale[1], sp.scale[2]);
  plane_center = plane_center * sp.displace;
  plane_center = area_co + plane_center;
  result[0] = normal.x;
  result[1] = normal.y;
  result[2] = normal.z;
  result[4] = area_co.x;
  result[5] = area_co.y;
  result[6] = area_co.z;
  result[28] = area_no.x;
  result[29] = area_no.y;
  result[30] = area_no.z;
  /* #clay_strips::calc_local_matrix: the axes, each normalized, scaled by the radius (the second by
   * the tip's scale too), then inverted (its 3x3 part by its adjugate; the location's part is minus
   * that times the center). */
  const float3 grab = float3(sp.grab_delta[0], sp.grab_delta[1], sp.grab_delta[2]);
  float3 x_axis = cross3(normal, grab);
  float3 y_axis = cross3(normal, x_axis);
  float3 z_axis = normal;
  if (sp.flip == 0) {
    z_axis = z_axis * -1.0f;
  }
  x_axis = normalize_or_zero(x_axis);
  y_axis = normalize_or_zero(y_axis);
  z_axis = normalize_or_zero(z_axis);
  const float3 c0 = x_axis * sp.radius;
  const float3 c1 = (y_axis * sp.radius) * sp.tip_scale_x;
  const float3 c2 = z_axis * sp.radius;
  const float3 r0 = cross3(c1, c2);
  const float3 r1 = cross3(c2, c0);
  const float3 r2 = cross3(c0, c1);
  const float det = c0.x * r0.x + c0.y * r0.y + c0.z * r0.z;
  const bool valid = (normal.x != 0.0f || normal.y != 0.0f || normal.z != 0.0f) && det != 0.0f &&
                     isfinite(det);
  result[3] = valid ? 1.0f : 0.0f;
  if (!valid) {
    for (int i = 8; i < 24; i++) {
      result[i] = 0.0f;
    }
    result[24] = result[25] = result[26] = 0.0f;
    result[27] = -1.0f;
    return;
  }
  const float det_inv = 1.0f / det;
  const float3 i0 = r0 * det_inv;
  const float3 i1 = r1 * det_inv;
  const float3 i2 = r2 * det_inv;
  /* By column: the inverse's rows are i0, i1, i2. */
  result[8] = i0.x;
  result[9] = i1.x;
  result[10] = i2.x;
  result[11] = i0.y;
  result[12] = i1.y;
  result[13] = i2.y;
  result[14] = i0.z;
  result[15] = i1.z;
  result[16] = i2.z;
  result[17] = -(i0.x * plane_center.x + i0.y * plane_center.y + i0.z * plane_center.z);
  result[18] = -(i1.x * plane_center.x + i1.y * plane_center.y + i1.z * plane_center.z);
  result[19] = -(i2.x * plane_center.x + i2.y * plane_center.y + i2.z * plane_center.z);
  /* #do_clay_strips_brush's offset. */
  float3 offset = normal * sp.bstrength;
  offset = offset * sp.radius;
  result[20] = offset.x;
  result[21] = offset.y;
  result[22] = offset.z;
  /* The box (-1..1, -1..1, 0..1) in the world: its middle, its farthest corner (a little more). */
  const float3 middle = plane_center + c2 * 0.5f;
  float radius = 0.0f;
  for (int corner = 0; corner < 8; corner++) {
    const float3 d = c0 * ((corner & 1) ? 1.0f : -1.0f) + c1 * ((corner & 2) ? 1.0f : -1.0f) +
                     c2 * ((corner & 4) ? 0.5f : -0.5f);
    radius = max(radius, length(d));
  }
  result[24] = middle.x;
  result[25] = middle.y;
  result[26] = middle.z;
  result[27] = radius * (1.0f + 1e-4f) + 1e-7f;
}

/* The Plane brush (`plane.cc`, #calc_grids): the factor from the vertex's place in the plane's
 * space (radius 1 across, the height above and the depth below), the move along the plane's
 * normal by its height. */
kernel void grids_plane(device float *positions [[buffer(0)]],
                        device const float *normals [[buffer(1)]],
                        device const float *masks [[buffer(2)]],
                        device const uint2 *tiles [[buffer(3)]],
                        constant Params &p [[buffer(4)]],
                        constant float *lut [[buffer(5)]],
                        device const float *automask [[buffer(10)]],
                        device const uchar *tex_pixels [[buffer(18)]],
                        uint3 group [[threadgroup_position_in_grid]],
                        uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.front_face != 0) {
    const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
    factor *= max(dot(view_normal, load3(normals, vert)), 0.0f);
  }
  float3 plane_space = float3(p.mat[0], p.mat[1], p.mat[2]) * position.x;
  plane_space += float3(p.mat[3], p.mat[4], p.mat[5]) * position.y;
  plane_space += float3(p.mat[6], p.mat[7], p.mat[8]) * position.z;
  plane_space += float3(p.mat[9], p.mat[10], p.mat[11]);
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
  /* #filter_distances_with_radius, #apply_hardness_to_distances, the curve: radius 1. */
  if (distance >= 1.0f || factor == 0.0f) {
    return;
  }
  if (p.hardness != 0.0f) {
    if (p.hardness == 1.0f) {
      distance = distance < p.hardness ? 0.0f : 1.0f;
    }
    else {
      distance = distance < p.hardness ? 0.0f : (distance - p.hardness) * (1.0f / (1.0f - p.hardness));
    }
  }
  if (distance >= 1.0f) {
    return;
  }
  factor *= curve_factor(p.curve_preset, distance, 1.0f, lut, p.lut_size);
  if (p.use_automask != 0) {
    factor *= automask[vert];
  }
  /* #calc_brush_texture_factors (the current position). */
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
    return;
  }
  positions[vert * 3] = position.x + p.offset[0] * factor;
  positions[vert * 3 + 1] = position.y + p.offset[1] * factor;
  positions[vert * 3 + 2] = position.z + p.offset[2] * factor;
}

/* Clay Strips (`clay_strips.cc`, #calc_grids): the factor from the vertex's place in the strip's
 * space, where the strip is the square -1..1 and the plane is z = 0. */
kernel void grids_clay_strips(device float *positions [[buffer(0)]],
                              device const float *normals [[buffer(1)]],
                              device const float *masks [[buffer(2)]],
                              device const uint2 *tiles [[buffer(3)]],
                              constant Params &p [[buffer(4)]],
                              constant float *lut [[buffer(5)]],
                              device const float *automask [[buffer(10)]],
                              device const float *gpu_result [[buffer(11)]],
                              device const uchar *tex_pixels [[buffer(18)]],
                              uint3 group [[threadgroup_position_in_grid]],
                              uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.front_face != 0) {
    const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
    factor *= max(dot(view_normal, load3(normals, vert)), 0.0f);
  }
  /* The strip space and offset: the GPU's own plane's (#grids_strip_plane, floats 8 to 22 of
   * buffer 11) with `offset_from_gpu`. */
  float m[12];
  float3 offset;
  if (p.offset_from_gpu != 0) {
    for (int i = 0; i < 12; i++) {
      m[i] = gpu_result[8 + i];
    }
    offset = float3(gpu_result[20], gpu_result[21], gpu_result[22]);
  }
  else {
    for (int i = 0; i < 12; i++) {
      m[i] = p.mat[i];
    }
    offset = float3(p.offset[0], p.offset[1], p.offset[2]);
  }
  /* #math::transform_point: the 3x3 part times the point, then the location. */
  float3 strip = float3(m[0], m[1], m[2]) * position.x;
  strip += float3(m[3], m[4], m[5]) * position.y;
  strip += float3(m[6], m[7], m[8]) * position.z;
  strip += float3(m[9], m[10], m[11]);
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
  /* #filter_distances_with_radius, #apply_hardness_to_distances, the curve: radius 1. */
  if (distance >= 1.0f || factor == 0.0f) {
    return;
  }
  if (p.hardness != 0.0f) {
    if (p.hardness == 1.0f) {
      distance = distance < p.hardness ? 0.0f : 1.0f;
    }
    else {
      distance = distance < p.hardness ? 0.0f : (distance - p.hardness) * (1.0f / (1.0f - p.hardness));
    }
  }
  if (distance >= 1.0f) {
    return;
  }
  factor *= curve_factor(p.curve_preset, distance, 1.0f, lut, p.lut_size);
  if (p.use_automask != 0) {
    factor *= automask[vert];
  }
  /* #calc_brush_texture_factors (the current position). */
  if (p.tex.enabled != 0 && factor != 0.0f) {
    factor *= sculpt_texture_value(p.tex, tex_pixels, position);
  }
  if (factor == 0.0f) {
    return;
  }
  positions[vert * 3] = position.x + offset.x * factor;
  positions[vert * 3 + 1] = position.y + offset.y * factor;
  positions[vert * 3 + 2] = position.z + offset.z * factor;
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
  int grid_size;
  int grid_area;
  int tiles;
  int pad;
};

static float area_weight(const float distance, const float radius_inv)
{
  const float p = 1.0f - distance * radius_inv;
  return clamp(3.0f * p * p - 2.0f * p * p * p, 0.0f, 1.0f);
}

/* The brush's area sample (#calc_area_normal_and_center_node_grids_sparse), summed by tile: 16
 * floats a tile (the weighted positions facing the view and not, their counts, then the same for
 * the normals). */
kernel void grids_area(device const float *positions [[buffer(0)]],
                       device const float *normals [[buffer(1)]],
                       device const uint2 *tiles [[buffer(3)]],
                       constant AreaParams &p [[buffer(4)]],
                       device float *sums [[buffer(6)]],
                       uint3 group [[threadgroup_position_in_grid]],
                       uint3 local [[thread_position_in_threadgroup]],
                       uint index [[thread_index_in_threadgroup]],
                       uint simd_lane [[thread_index_in_simdgroup]],
                       uint simd_group [[simdgroup_index_in_threadgroup]])
{
  threadgroup float group_sums[4][16];
  float3 co[2] = {float3(0.0f), float3(0.0f)};
  float3 no[2] = {float3(0.0f), float3(0.0f)};
  float count_co[2] = {0.0f, 0.0f};
  float count_no[2] = {0.0f, 0.0f};

  const uint2 tile = tiles[group.x];
  const int tx = int(tile.y & 0xffffu);
  const int ty = int(tile.y >> 16);
  const int x0 = tx * 8, y0 = ty * 8;
  const int x1 = tx == p.tiles - 1 ? p.grid_size : x0 + 8;
  const int y1 = ty == p.tiles - 1 ? p.grid_size : y0 + 8;
  const int x = x0 + int(local.x), y = y0 + int(local.y);
  if (x < x1 && y < y1) {
    const uint vert = tile.x * uint(p.grid_area) + uint(y * p.grid_size + x);
    const float3 location = float3(p.location[0], p.location[1], p.location[2]);
    const float3 position = load3(positions, vert);
    const float3 delta = location - position;
    const float distance_sq = dot(delta, delta);
    const bool needs_normal = p.use_normal != 0 && distance_sq <= p.normal_radius_sq;
    const bool needs_center = p.use_center != 0 && distance_sq <= p.position_radius_sq;
    if (needs_normal || needs_center) {
      const float3 normal = load3(normals, vert);
      const float distance = sqrt(distance_sq);
      const float3 view_normal = float3(p.view_normal[0], p.view_normal[1], p.view_normal[2]);
      const int flip = dot(view_normal, normal) <= 0.0f ? 1 : 0;
      if (needs_center) {
        const float afactor = area_weight(distance, p.position_radius_inv);
        co[flip] = location + (position - location) * (1.0f - afactor);
        count_co[flip] = 1.0f;
      }
      if (needs_normal) {
        no[flip] = normal * area_weight(distance, p.normal_radius_inv);
        count_no[flip] = 1.0f;
      }
    }
  }
  float values[16] = {co[0].x, co[0].y, co[0].z, co[1].x, co[1].y, co[1].z, count_co[0], count_co[1],
                      no[0].x, no[0].y, no[0].z, no[1].x, no[1].y, no[1].z, count_no[0], count_no[1]};
  for (int i = 0; i < 16; i++) {
    values[i] = simd_sum(values[i]);
  }
  if (simd_lane == 0) {
    for (int i = 0; i < 16; i++) {
      group_sums[simd_group][i] = values[i];
    }
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (index < 16) {
    float total = 0.0f;
    for (uint g = 0; g < (81u + 31u) / 32u; g++) {
      total += group_sums[g][index];
    }
    sums[group.x * 16 + index] = total;
  }
}

/* #normal_quad_v3 of the grid's quad at (x, y), the same steps. */
static float3 quad_normal(device const float *positions, const uint base, const int gs, const int x,
                          const int y)
{
  const float3 v1 = load3(positions, base + uint((y + 1) * gs + x));
  const float3 v2 = load3(positions, base + uint((y + 1) * gs + x + 1));
  const float3 v3 = load3(positions, base + uint(y * gs + x + 1));
  const float3 v4 = load3(positions, base + uint(y * gs + x));
  const float3 n1 = v1 - v3;
  const float3 n2 = v2 - v4;
  float3 n = float3(n1.y * n2.z - n1.z * n2.y, n1.z * n2.x - n1.x * n2.z, n1.x * n2.y - n1.y * n2.x);
  float d = n.x * n.x + n.y * n.y + n.z * n.z;
  if (d > 1.0e-35f) {
    d = sqrt(d);
    n = n * (1.0f / d);
  }
  else {
    n = float3(0.0f);
  }
  return n;
}

/* The normals of the tiles' vertices not within one of the grid's edges (#grid_vert_normal: the
 * four quads around, summed in its order, times a quarter). Each thread first makes one of the 9 by
 * 9 quads around the tile (#quad_normal) into threadgroup memory, so every quad is made once, not
 * four times; the sums are the same, bit for bit. */
kernel void grid_tile_normals(device const float *positions [[buffer(0)]],
                              device float *normals [[buffer(1)]],
                              device const uint2 *tiles [[buffer(3)]],
                              constant Params &p [[buffer(4)]],
                              uint3 group [[threadgroup_position_in_grid]],
                              uint3 local [[thread_position_in_threadgroup]])
{
  threadgroup float3 quads[9][9];
  const uint2 tile = tiles[group.x];
  const int gs = p.grid_size;
  const uint base = tile.x * uint(p.grid_area);
  const int x0 = int(tile.y & 0xffffu) * 8, y0 = int(tile.y >> 16) * 8;
  /* Quad (x0 - 1 + local.x, y0 - 1 + local.y). */
  const int qx = x0 - 1 + int(local.x), qy = y0 - 1 + int(local.y);
  if (qx >= 0 && qy >= 0 && qx < gs - 1 && qy < gs - 1) {
    quads[local.y][local.x] = quad_normal(positions, base, gs, qx, qy);
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  int x, y;
  uint vert;
  if (!tile_vertex(p, tile, local, x, y, vert)) {
    return;
  }
  if (x <= 1 || y <= 1 || x >= gs - 2 || y >= gs - 2) {
    return;
  }
  /* Quad (x, y) is at (local.x + 1, local.y + 1). */
  const uint lx = local.x, ly = local.y;
  float3 sum = float3(0.0f);
  sum += quads[ly + 1][lx + 1];
  sum += quads[ly + 1][lx];
  sum += quads[ly][lx];
  sum += quads[ly][lx + 1];
  sum = sum * (1.0f / 4.0f);
  normals[vert * 3] = sum.x;
  normals[vert * 3 + 1] = sum.y;
  normals[vert * 3 + 2] = sum.z;
}

/* The bounds of tiles (as #tile_bounds_calc: a tile's 8x8 quads, so its vertices up to and with
 * the next tile's first row and column). */
kernel void grid_tile_bounds(device const float *positions [[buffer(0)]],
                             device const uint2 *tiles [[buffer(3)]],
                             constant Params &p [[buffer(4)]],
                             device float *bounds [[buffer(6)]],
                             uint3 group [[threadgroup_position_in_grid]],
                             uint3 local [[thread_position_in_threadgroup]],
                             uint index [[thread_index_in_threadgroup]],
                             uint simd_lane [[thread_index_in_simdgroup]],
                             uint simd_group [[simdgroup_index_in_threadgroup]])
{
  threadgroup float3 group_min[4];
  threadgroup float3 group_max[4];
  const uint2 tile = tiles[group.x];
  const int tx = int(tile.y & 0xffffu);
  const int ty = int(tile.y >> 16);
  const int quads = p.grid_size - 1;
  const int x0 = tx * 8, y0 = ty * 8;
  const int x1 = min(x0 + 8, quads), y1 = min(y0 + 8, quads);
  const int x = x0 + int(local.x), y = y0 + int(local.y);
  float3 lo = float3(INFINITY), hi = float3(-INFINITY);
  if (x <= x1 && y <= y1) {
    lo = hi = load3(positions, tile.x * uint(p.grid_area) + uint(y * p.grid_size + x));
  }
  lo = simd_min(lo);
  hi = simd_max(hi);
  if (simd_lane == 0) {
    group_min[simd_group] = lo;
    group_max[simd_group] = hi;
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (index == 0) {
    for (uint g = 1; g < (81u + 31u) / 32u; g++) {
      lo = min(lo, group_min[g]);
      hi = max(hi, group_max[g]);
    }
    device float *out = bounds + group.x * 6;
    out[0] = lo.x; out[1] = lo.y; out[2] = lo.z;
    out[3] = hi.x; out[4] = hi.y; out[5] = hi.z;
  }
}

/* Queued dabs (#DabQueue): the GPU's own tile bounds and moved-tile marks, by global tile
 * (grid * tiles_per_grid + tile). */
struct CullParams {
  float center[3];
  float radius_sq;
  uint task_count;
  uint tiles_per_grid;
  uint epoch;
  int tiles;
  /* The sphere from buffer 11 (#grids_strip_plane, floats 24 to 27; radius -1: nothing). */
  int sphere_from_gpu;
  /* Grids the dab may not move (buffer 21, one value a grid of the list): a reached tile of one
   * sets the gate (buffer 22) instead, and #grid_cull_gate then empties the dab. */
  int use_fringe;
};

static uint global_tile(constant CullParams &c, const uint2 tile)
{
  return tile.x * c.tiles_per_grid + (tile.y >> 16) * uint(c.tiles) + (tile.y & 0xffffu);
}

/* The queued dab's `index`th tile: every tile of its grids, a grid's in rows (as the CPU lists
 * them), as (grid, x | y << 16). */
static uint2 queued_tile(constant CullParams &c, device const uint *grids, const uint index)
{
  const uint t = index % c.tiles_per_grid;
  return uint2(grids[index / c.tiles_per_grid], (t % uint(c.tiles)) | ((t / uint(c.tiles)) << 16));
}

/* Marks a tile moved by this dab, appending it to `moved` the first time (the bounds pass's
 * dispatch size in `moved_args`). */
static void mark_moved(constant CullParams &c,
                       device atomic_uint *epochs,
                       device uint *moved,
                       device atomic_uint *moved_args,
                       const uint id)
{
  if (atomic_exchange_explicit(&epochs[id], c.epoch, memory_order_relaxed) != c.epoch) {
    moved[atomic_fetch_add_explicit(&moved_args[0], 1u, memory_order_relaxed)] = id;
  }
}

/* The dab's reached tiles (as #grids_dab_tiles chooses them, from the current tile bounds) out of
 * every tile of its nodes, appended to `reached` (the brush pass's dispatch size in `args`), and
 * marked moved by this dab with the tiles before them that share their first row or column. */
kernel void grid_tile_cull(device const uint *grids [[buffer(3)]],
                           constant CullParams &c [[buffer(12)]],
                           device const float *tile_bounds [[buffer(13)]],
                           device atomic_uint *epochs [[buffer(14)]],
                           device uint2 *reached [[buffer(15)]],
                           device atomic_uint *args [[buffer(16)]],
                           device uint *moved [[buffer(19)]],
                           device atomic_uint *moved_args [[buffer(20)]],
                           device const float *gpu_result [[buffer(11)]],
                           device const uint *fringe [[buffer(21)]],
                           device atomic_uint *gate [[buffer(22)]],
                           uint index [[thread_position_in_grid]])
{
  if (index >= c.task_count) {
    return;
  }
  float3 center = float3(c.center[0], c.center[1], c.center[2]);
  float radius_sq = c.radius_sq;
  if (c.sphere_from_gpu != 0) {
    const float radius = gpu_result[27];
    if (radius < 0.0f) {
      return;
    }
    center = float3(gpu_result[24], gpu_result[25], gpu_result[26]);
    radius_sq = radius * radius * (1.0f + 1e-5f) + 1e-12f;
  }
  const uint2 tile = queued_tile(c, grids, index);
  const uint id = global_tile(c, tile);
  device const float *b = tile_bounds + id * 6;
  const float3 nearest = clamp(center, float3(b[0], b[1], b[2]), float3(b[3], b[4], b[5]));
  const float3 d = nearest - center;
  if (d.x * d.x + d.y * d.y + d.z * d.z > radius_sq) {
    return;
  }
  if (c.use_fringe != 0 && fringe[index / c.tiles_per_grid] != 0u) {
    atomic_store_explicit(&gate[0], 1u, memory_order_relaxed);
    return;
  }
  reached[atomic_fetch_add_explicit(&args[0], 1u, memory_order_relaxed)] = tile;
  const int tx = int(tile.y & 0xffffu), ty = int(tile.y >> 16);
  mark_moved(c, epochs, moved, moved_args, id);
  if (tx > 0) {
    mark_moved(c, epochs, moved, moved_args, id - 1);
  }
  if (ty > 0) {
    mark_moved(c, epochs, moved, moved_args, id - uint(c.tiles));
    if (tx > 0) {
      mark_moved(c, epochs, moved, moved_args, id - uint(c.tiles) - 1);
    }
  }
}

/* After #grid_tile_cull with `use_fringe`: when the gate was set (the dab reaches a grid it may
 * not move), both dispatch sizes go to zero (no brush pass, no bounds) and float 31 of buffer 11
 * says so. One thread. */
kernel void grid_cull_gate(device uint *args [[buffer(16)]],
                           device const uint *gate [[buffer(22)]],
                           device float *result [[buffer(11)]])
{
  if (gate[0] != 0u) {
    args[0] = 0u;
    args[3] = 0u;
    result[31] = 1.0f;
  }
  else {
    result[31] = 0.0f;
  }
}

/* #grid_tile_bounds for the tiles this dab moved (the cull's list, one threadgroup each), into the
 * GPU's own tile bounds. */
kernel void grid_tile_bounds_queued(device const float *positions [[buffer(0)]],
                                    constant Params &p [[buffer(4)]],
                                    constant CullParams &c [[buffer(12)]],
                                    device float *tile_bounds [[buffer(13)]],
                                    device const uint *moved [[buffer(19)]],
                                    uint3 group [[threadgroup_position_in_grid]],
                                    uint3 local [[thread_position_in_threadgroup]],
                                    uint index [[thread_index_in_threadgroup]],
                                    uint simd_lane [[thread_index_in_simdgroup]],
                                    uint simd_group [[simdgroup_index_in_threadgroup]])
{
  threadgroup float3 group_min[4];
  threadgroup float3 group_max[4];
  const uint id = moved[group.x];
  const uint t = id % c.tiles_per_grid;
  const uint2 tile = uint2(id / c.tiles_per_grid, 0u);
  const int tx = int(t % uint(c.tiles));
  const int ty = int(t / uint(c.tiles));
  const int quads = p.grid_size - 1;
  const int x0 = tx * 8, y0 = ty * 8;
  const int x1 = min(x0 + 8, quads), y1 = min(y0 + 8, quads);
  const int x = x0 + int(local.x), y = y0 + int(local.y);
  float3 lo = float3(INFINITY), hi = float3(-INFINITY);
  if (x <= x1 && y <= y1) {
    lo = hi = load3(positions, tile.x * uint(p.grid_area) + uint(y * p.grid_size + x));
  }
  lo = simd_min(lo);
  hi = simd_max(hi);
  if (simd_lane == 0) {
    group_min[simd_group] = lo;
    group_max[simd_group] = hi;
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (index == 0) {
    for (uint g = 1; g < (81u + 31u) / 32u; g++) {
      lo = min(lo, group_min[g]);
      hi = max(hi, group_max[g]);
    }
    device float *out = tile_bounds + id * 6;
    out[0] = lo.x; out[1] = lo.y; out[2] = lo.z;
    out[3] = hi.x; out[4] = hi.y; out[5] = hi.z;
  }
}
/* The stroke's location raycast against the current positions (#node_raycast_grids,
 * #ray_face_intersection_quad, #isect_ray_tri_watertight_v3 in the CPU's operation order, without
 * contraction): a thread a tile of every grid tests the ray against the tile's bounds (the GPU's
 * copy of #GridsNode::tile_bounds_, #DabQueue::tile_bounds) and lists the tiles it meets, then a
 * threadgroup a listed tile tests its quads, the nearest depth by an atomic minimum on its bits
 * (depths are positive). */
struct RayParams {
  float start[3];
  float start_depth;
  float inv_normal[3];
  float sx;
  float sy;
  float sz;
  int kx;
  int ky;
  int kz;
  int grid_size;
  int grid_area;
  int tiles;
  uint tiles_per_grid;
  uint tile_count;
};

static bool ray_tri(constant RayParams &r, const float3 o, const float3 v0, const float3 v1,
                    const float3 v2, thread float &lambda)
{
  const float3 a = float3(v0.x - o.x, v0.y - o.y, v0.z - o.z);
  const float3 b = float3(v1.x - o.x, v1.y - o.y, v1.z - o.z);
  const float3 c = float3(v2.x - o.x, v2.y - o.y, v2.z - o.z);
  const float a_kx = a[r.kx], a_ky = a[r.ky], a_kz = a[r.kz];
  const float b_kx = b[r.kx], b_ky = b[r.ky], b_kz = b[r.kz];
  const float c_kx = c[r.kx], c_ky = c[r.ky], c_kz = c[r.kz];
  const float ax = a_kx - r.sx * a_kz;
  const float ay = a_ky - r.sy * a_kz;
  const float bx = b_kx - r.sx * b_kz;
  const float by = b_ky - r.sy * b_kz;
  const float cx = c_kx - r.sx * c_kz;
  const float cy = c_ky - r.sy * c_kz;
  const float u = cx * by - cy * bx;
  const float v = ax * cy - ay * cx;
  const float w = bx * ay - by * ax;
  if ((u < 0.0f || v < 0.0f || w < 0.0f) && (u > 0.0f || v > 0.0f || w > 0.0f)) {
    return false;
  }
  const float det = u + v + w;
  if (det == 0.0f || !isfinite(det)) {
    return false;
  }
  const uint sign_det = as_type<uint>(det) & 0x80000000u;
  const float t = (u * a_kz + v * b_kz + w * c_kz) * r.sz;
  const float sign_t = as_type<float>(as_type<uint>(t) ^ sign_det);
  if (sign_t < 0.0f) {
    return false;
  }
  const float inv_det = precise::divide(1.0f, det);
  lambda = t * inv_det;
  return true;
}

/* The tiles whose bounds the ray meets (#ray_hits_box, up to the start depth), appended to `hits`
 * (the quad pass's dispatch size in `args`). */
kernel void grid_ray_cull(constant RayParams &r [[buffer(12)]],
                          device const float *tile_bounds [[buffer(13)]],
                          device uint *hits [[buffer(19)]],
                          device atomic_uint *args [[buffer(20)]],
                          uint id [[thread_position_in_grid]])
{
  if (id >= r.tile_count) {
    return;
  }
  device const float *b = tile_bounds + id * 6;
  float3 lo = float3(b[0], b[1], b[2]), hi = float3(b[3], b[4], b[5]);
  const float3 pad = (hi - lo) * 1e-4f + float3(1e-6f);
  lo -= pad;
  hi += pad;
  float t_near = 0.0f, t_far = r.start_depth;
  for (int i = 0; i < 3; i++) {
    float t0 = (lo[i] - r.start[i]) * r.inv_normal[i];
    float t1 = (hi[i] - r.start[i]) * r.inv_normal[i];
    if (isnan(t0) || isnan(t1)) {
      if (r.start[i] < lo[i] || r.start[i] > hi[i]) {
        return;
      }
      continue;
    }
    if (t0 > t1) {
      const float swap = t0;
      t0 = t1;
      t1 = swap;
    }
    t_near = max(t_near, t0);
    t_far = min(t_far, t1);
    if (t_near > t_far) {
      return;
    }
  }
  hits[atomic_fetch_add_explicit(&args[0], 1u, memory_order_relaxed)] = id;
}

kernel void grid_raycast(device const float *positions [[buffer(0)]],
                         constant RayParams &r [[buffer(12)]],
                         device atomic_uint *result [[buffer(15)]],
                         device const uint *hits [[buffer(19)]],
                         uint3 group [[threadgroup_position_in_grid]],
                         uint3 local [[thread_position_in_threadgroup]])
{
  threadgroup float3 verts[9][9];
  const uint id = hits[group.x];
  const uint grid = id / r.tiles_per_grid;
  const uint tile = id % r.tiles_per_grid;
  const int tx = int(tile % uint(r.tiles)), ty = int(tile / uint(r.tiles));
  const int quads = r.grid_size - 1;
  const int x0 = tx * 8, y0 = ty * 8;
  const int x1 = min(x0 + 8, quads), y1 = min(y0 + 8, quads);
  const int x = x0 + int(local.x), y = y0 + int(local.y);
  if (x <= x1 && y <= y1) {
    const uint vert = grid * uint(r.grid_area) + uint(y * r.grid_size + x);
    verts[local.y][local.x] = float3(
        positions[vert * 3], positions[vert * 3 + 1], positions[vert * 3 + 2]);
  }
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (x >= x1 || y >= y1) {
    return;
  }
  const int lx = int(local.x), ly = int(local.y);
  const float3 o = float3(r.start[0], r.start[1], r.start[2]);
  float best = r.start_depth;
  float d;
  if (ray_tri(r, o, verts[ly + 1][lx], verts[ly + 1][lx + 1], verts[ly][lx + 1], d) && d < best) {
    best = d;
  }
  else if (ray_tri(r, o, verts[ly + 1][lx], verts[ly][lx + 1], verts[ly][lx], d) && d < best) {
    best = d;
  }
  if (best < r.start_depth) {
    atomic_fetch_min_explicit(result, as_type<uint>(best), memory_order_relaxed);
  }
}
/* Mask Filter Smooth on multires (F6; #smooth_mask_grids in `sculpt_filter_mask.cc`): a grid
 * vertex off the grid's edges, from the masks before the iteration: the four neighbors' sum in
 * #neighbor_coords_inner_get's order over their number (#average_data_grids), half of the way
 * from the old mask to it (#mix_new_masks), clamped (#clamp_mask). Out in the node order of the
 * filter's `new_masks`: `slot_out[s]` is where grid `slot_grid[s]` starts there. The edge vertices
 * are #grids_mask_smooth_band's. */
kernel void grids_mask_smooth(device const float *masks [[buffer(0)]],
                              device float *out [[buffer(1)]],
                              device const uint *slot_grid [[buffer(2)]],
                              device const uint *slot_out [[buffer(3)]],
                              constant uint4 &dims [[buffer(4)]],
                              uint gid [[thread_position_in_grid]])
{
  const uint grid_size = dims.x, grid_area = dims.y, slots = dims.z;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  const uint x = offset % grid_size, y = offset / grid_size;
  if (x == 0u || y == 0u || x == grid_size - 1u || y == grid_size - 1u) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + offset;
  float sum = 0.0f;
  sum += masks[vert - grid_size];
  sum += masks[vert + grid_size];
  sum += masks[vert - 1u];
  sum += masks[vert + 1u];
  const float average = sum / 4.0f;
  const float old_mask = masks[vert];
  const float mixed = old_mask + (average - old_mask) * 0.5f;
  out[slot_out[slot] + offset] = mixed < 0.0f ? 0.0f : (1.0f < mixed ? 1.0f : mixed);
}

/* #grids_mask_smooth for the vertices on grid edges: `count` of them, vertex `verts[i]` (a
 * global grid vertex index) into `out[outs[i]]`, its neighbors `nbrs[nbr_first[i] ..
 * nbr_first[i + 1]]` in #BKE_subdiv_ccg_neighbor_coords_get's order. */
kernel void grids_mask_smooth_band(device const float *masks [[buffer(0)]],
                                   device float *out [[buffer(1)]],
                                   device const uint *verts [[buffer(2)]],
                                   device const uint *outs [[buffer(3)]],
                                   device const uint *nbr_first [[buffer(4)]],
                                   device const uint *nbrs [[buffer(5)]],
                                   constant uint &count [[buffer(6)]],
                                   uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint first = nbr_first[i], last = nbr_first[i + 1u];
  float sum = 0.0f;
  for (uint k = first; k < last; k++) {
    sum += masks[nbrs[k]];
  }
  const float n = float(last - first);
  const float average = n == 0.0f ? 0.0f : sum / n;
  const float old_mask = masks[verts[i]];
  const float mixed = old_mask + (average - old_mask) * 0.5f;
  out[outs[i]] = mixed < 0.0f ? 0.0f : (1.0f < mixed ? 1.0f : mixed);
}
/* Mesh Filter Smooth on multires (F6; #calc_smooth_filter): a grid vertex off the grid's edges,
 * from the positions before the step: the average of its four neighbors (each times a quarter, in
 * #neighbor_coords_inner_get's order, as #average_positions), the move toward it by the factor
 * (#fill_factor_from_hide_and_mask, the strength, clamped to [-1, 1]), into `scratch` (3 floats
 * per vertex, `slot * grid_area + offset`). The edge vertices are #grids_filter_smooth_band's. */
kernel void grids_filter_smooth(device const float *positions [[buffer(0)]],
                                device float *scratch [[buffer(1)]],
                                device const uint *slot_grid [[buffer(2)]],
                                constant uint4 &dims [[buffer(4)]],
                                device const float *masks [[buffer(5)]],
                                constant float &strength [[buffer(6)]],
                                uint gid [[thread_position_in_grid]])
{
  const uint grid_size = dims.x, grid_area = dims.y, slots = dims.z, use_mask = dims.w;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  const uint x = offset % grid_size, y = offset / grid_size;
  if (x == 0u || y == 0u || x == grid_size - 1u || y == grid_size - 1u) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + offset;
  float factor = use_mask != 0u ? 1.0f - masks[vert] : 1.0f;
  factor *= strength;
  factor = factor < -1.0f ? -1.0f : (1.0f < factor ? 1.0f : factor);
  const float3 position = load3(positions, vert);
  float3 average = float3(0.0f);
  average += load3(positions, vert - grid_size) * 0.25f;
  average += load3(positions, vert + grid_size) * 0.25f;
  average += load3(positions, vert - 1u) * 0.25f;
  average += load3(positions, vert + 1u) * 0.25f;
  const float3 moved = position + (average - position) * factor;
  device float *out = scratch + (slot * grid_area + offset) * 3u;
  out[0] = moved.x;
  out[1] = moved.y;
  out[2] = moved.z;
}

/* #grids_filter_smooth for the vertices on grid edges: `count` of them, vertex `verts[i]` into
 * `scratch` at `outs[i]`, its neighbors `nbrs[nbr_first[i] .. nbr_first[i + 1]]` (none: it stays). */
kernel void grids_filter_smooth_band(device const float *positions [[buffer(0)]],
                                     device float *scratch [[buffer(1)]],
                                     device const uint *verts [[buffer(2)]],
                                     device const uint *outs [[buffer(3)]],
                                     device const uint *nbr_first [[buffer(4)]],
                                     device const uint *nbrs [[buffer(5)]],
                                     constant uint &count [[buffer(6)]],
                                     device const float *masks [[buffer(7)]],
                                     constant float2 &strength_mask [[buffer(8)]],
                                     uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint vert = verts[i];
  const float3 position = load3(positions, vert);
  float3 moved = position;
  const uint first = nbr_first[i], last = nbr_first[i + 1u];
  if (last > first) {
    const float rcp = 1.0f / float(last - first);
    float3 average = float3(0.0f);
    for (uint k = first; k < last; k++) {
      average += load3(positions, nbrs[k]) * rcp;
    }
    float factor = strength_mask.y != 0.0f ? 1.0f - masks[vert] : 1.0f;
    factor *= strength_mask.x;
    factor = factor < -1.0f ? -1.0f : (1.0f < factor ? 1.0f : factor);
    moved = position + (average - position) * factor;
  }
  device float *out = scratch + outs[i] * 3u;
  out[0] = moved.x;
  out[1] = moved.y;
  out[2] = moved.z;
}

/* The new positions of #grids_filter_smooth, written back: every vertex of the slots' grids. */
kernel void grids_filter_apply(device float *positions [[buffer(0)]],
                               device const float *scratch [[buffer(1)]],
                               device const uint *slot_grid [[buffer(2)]],
                               constant uint4 &dims [[buffer(4)]],
                               uint gid [[thread_position_in_grid]])
{
  const uint grid_area = dims.y, slots = dims.z;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  const uint vert = slot_grid[slot] * grid_area + offset;
  device const float *src = scratch + gid * 3u;
  positions[vert * 3u] = src[0];
  positions[vert * 3u + 1u] = src[1];
  positions[vert * 3u + 2u] = src[2];
}

/* Mesh Filter Sharpen on multires (F6; #calc_sharpen_filter), from the moved neighbors' sum
 * `disp_sharpen` and the neighbor average `smooth`: the move as the CPU makes it, in its order
 * (#calc_sharpen_detail_translations, the factor 1 - mask times the strength clamped to [0, 0.5]).
 * `params`: strength, smooth ratio, intensify-detail strength, masks used. */
static float3 sharpen_moved(const float3 position,
                            const float3 smooth,
                            float3 disp_sharpen,
                            const float sharpen,
                            const float3 detail,
                            const float mask,
                            const float4 params)
{
  disp_sharpen *= (1.0f - sharpen);
  float3 translation = disp_sharpen;
  float3 disp_avg = smooth - position;
  disp_avg = disp_avg * params.y * (sharpen * sharpen);
  translation += disp_avg;
  if (params.z > 0.0f) {
    translation += detail * -params.z * sharpen;
  }
  float factor = params.w != 0.0f ? 1.0f - mask : 1.0f;
  factor *= params.x;
  factor = factor < 0.0f ? 0.0f : (0.5f < factor ? 0.5f : factor);
  translation *= factor;
  return position + translation;
}

/* Mesh Filter Sharpen, a grid vertex off the grid's edges, from the positions before the step:
 * its four neighbors in #neighbor_coords_inner_get's order (#average_data_grids's sum over 4, and
 * the neighbors' moves times their sharpen factors), into `scratch` as #grids_filter_smooth. */
kernel void grids_filter_sharpen(device const float *positions [[buffer(0)]],
                                 device float *scratch [[buffer(1)]],
                                 device const uint *slot_grid [[buffer(2)]],
                                 constant uint4 &dims [[buffer(4)]],
                                 device const float *masks [[buffer(5)]],
                                 constant float4 &params [[buffer(6)]],
                                 device const float *sharpen [[buffer(7)]],
                                 device const float *detail [[buffer(8)]],
                                 uint gid [[thread_position_in_grid]])
{
  const uint grid_size = dims.x, grid_area = dims.y, slots = dims.z;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  const uint x = offset % grid_size, y = offset / grid_size;
  if (x == 0u || y == 0u || x == grid_size - 1u || y == grid_size - 1u) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + offset;
  const float3 position = load3(positions, vert);
  const uint n[4] = {vert - grid_size, vert + grid_size, vert - 1u, vert + 1u};
  float3 sum = float3(0.0f);
  float3 disp_sharpen = float3(0.0f);
  for (uint k = 0u; k < 4u; k++) {
    const float3 p = load3(positions, n[k]);
    sum += p;
    disp_sharpen += (p - position) * sharpen[n[k]];
  }
  const float3 moved = sharpen_moved(position,
                                     sum / 4.0f,
                                     disp_sharpen,
                                     sharpen[vert],
                                     load3(detail, vert),
                                     params.w != 0.0f ? masks[vert] : 0.0f,
                                     params);
  device float *out = scratch + (slot * grid_area + offset) * 3u;
  out[0] = moved.x;
  out[1] = moved.y;
  out[2] = moved.z;
}

/* #grids_filter_sharpen for the vertices on grid edges (#grids_filter_smooth_band's lists); with
 * no neighbors the average is zero, as #math::safe_divide makes it on the CPU. */
kernel void grids_filter_sharpen_band(device const float *positions [[buffer(0)]],
                                      device float *scratch [[buffer(1)]],
                                      device const uint *verts [[buffer(2)]],
                                      device const uint *outs [[buffer(3)]],
                                      device const uint *nbr_first [[buffer(4)]],
                                      device const uint *nbrs [[buffer(5)]],
                                      constant uint &count [[buffer(6)]],
                                      device const float *masks [[buffer(7)]],
                                      constant float4 &params [[buffer(8)]],
                                      device const float *sharpen [[buffer(9)]],
                                      device const float *detail [[buffer(10)]],
                                      uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint vert = verts[i];
  const float3 position = load3(positions, vert);
  const uint first = nbr_first[i], last = nbr_first[i + 1u];
  float3 sum = float3(0.0f);
  float3 disp_sharpen = float3(0.0f);
  for (uint k = first; k < last; k++) {
    const float3 p = load3(positions, nbrs[k]);
    sum += p;
    disp_sharpen += (p - position) * sharpen[nbrs[k]];
  }
  const float3 smooth = last > first ? sum / float(last - first) : float3(0.0f);
  const float3 moved = sharpen_moved(position,
                                     smooth,
                                     disp_sharpen,
                                     sharpen[vert],
                                     load3(detail, vert),
                                     params.w != 0.0f ? masks[vert] : 0.0f,
                                     params);
  device float *out = scratch + outs[i] * 3u;
  out[0] = moved.x;
  out[1] = moved.y;
  out[2] = moved.z;
}
/* Mesh Filter Surface Smooth on multires (F6; #calc_surface_smooth_filter). `params`: strength,
 * shape preservation (alpha), current vertex (beta), masks used. The factor: 1 - mask times the
 * strength, clamped to [0, 1]. */
static float surface_factor(device const float *masks, const uint vert, const float4 params)
{
  float factor = params.w != 0.0f ? 1.0f - masks[vert] : 1.0f;
  factor *= params.x;
  return factor < 0.0f ? 0.0f : (1.0f < factor ? 1.0f : factor);
}

/* Its first pass for one vertex (#surface_smooth_laplacian_step), from the positions before the
 * step: the laplacian displacement into `lap` (the filter's, per grid vertex) and the moved
 * position into `scratch` at `out`. `orig` is per vertex of the filter's grids (as `scratch`). */
static void surface_first(device const float *positions,
                          device float *scratch,
                          device const float *masks,
                          device const float *orig,
                          device float *lap,
                          const uint vert,
                          const uint out,
                          const float3 average,
                          const float4 params)
{
  const float3 position = load3(positions, vert);
  const float3 weighted_o = load3(orig, out) * params.y;
  const float3 weighted_q = position * (1.0f - params.y);
  const float3 d = weighted_o + weighted_q;
  const float3 disp = average - d;
  lap[vert * 3u] = disp.x;
  lap[vert * 3u + 1u] = disp.y;
  lap[vert * 3u + 2u] = disp.z;
  float3 translation = average - position;
  translation *= surface_factor(masks, vert, params);
  const float3 moved = position + translation;
  scratch[out * 3u] = moved.x;
  scratch[out * 3u + 1u] = moved.y;
  scratch[out * 3u + 2u] = moved.z;
}

/* Its second pass (#surface_smooth_displace_step), once every laplacian is made: the position
 * after the first pass (`scratch`) moved back, written to `positions`. */
static void surface_second(device float *positions,
                           device const float *scratch,
                           device const float *masks,
                           device const float *lap,
                           const uint vert,
                           const uint out,
                           const float3 average_lap,
                           const float4 params)
{
  float3 b_current_vert = average_lap * (1.0f - params.z);
  b_current_vert += load3(lap, vert) * params.z;
  float3 translation = -b_current_vert;
  translation *= surface_factor(masks, vert, params);
  const float3 moved = load3(scratch, out) + translation;
  positions[vert * 3u] = moved.x;
  positions[vert * 3u + 1u] = moved.y;
  positions[vert * 3u + 2u] = moved.z;
}

/* A grid vertex off the grid's edges: the average of its four neighbors' values as
 * #average_data_grids makes it (their sum over 4). */
static float3 inner_average(device const float *values, const uint vert, const uint grid_size)
{
  float3 sum = float3(0.0f);
  sum += load3(values, vert - grid_size);
  sum += load3(values, vert + grid_size);
  sum += load3(values, vert - 1u);
  sum += load3(values, vert + 1u);
  return sum / 4.0f;
}

/* A grid-edge vertex: the average over its neighbor list; none gives zero (#math::safe_divide). */
static float3 band_average(device const float *values,
                           device const uint *nbrs,
                           const uint first,
                           const uint last)
{
  float3 sum = float3(0.0f);
  for (uint k = first; k < last; k++) {
    sum += load3(values, nbrs[k]);
  }
  return last > first ? sum / float(last - first) : float3(0.0f);
}

kernel void grids_filter_surface_first(device const float *positions [[buffer(0)]],
                                       device float *scratch [[buffer(1)]],
                                       device const uint *slot_grid [[buffer(2)]],
                                       constant uint4 &dims [[buffer(4)]],
                                       device const float *masks [[buffer(5)]],
                                       constant float4 &params [[buffer(6)]],
                                       device const float *orig [[buffer(7)]],
                                       device float *lap [[buffer(8)]],
                                       uint gid [[thread_position_in_grid]])
{
  const uint grid_size = dims.x, grid_area = dims.y, slots = dims.z;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  const uint x = offset % grid_size, y = offset / grid_size;
  if (x == 0u || y == 0u || x == grid_size - 1u || y == grid_size - 1u) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + offset;
  surface_first(positions,
                scratch,
                masks,
                orig,
                lap,
                vert,
                gid,
                inner_average(positions, vert, grid_size),
                params);
}

kernel void grids_filter_surface_first_band(device const float *positions [[buffer(0)]],
                                            device float *scratch [[buffer(1)]],
                                            device const uint *verts [[buffer(2)]],
                                            device const uint *outs [[buffer(3)]],
                                            device const uint *nbr_first [[buffer(4)]],
                                            device const uint *nbrs [[buffer(5)]],
                                            constant uint &count [[buffer(6)]],
                                            device const float *masks [[buffer(7)]],
                                            constant float4 &params [[buffer(8)]],
                                            device const float *orig [[buffer(9)]],
                                            device float *lap [[buffer(10)]],
                                            uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  surface_first(positions,
                scratch,
                masks,
                orig,
                lap,
                verts[i],
                outs[i],
                band_average(positions, nbrs, nbr_first[i], nbr_first[i + 1u]),
                params);
}

kernel void grids_filter_surface_second(device float *positions [[buffer(0)]],
                                        device const float *scratch [[buffer(1)]],
                                        device const uint *slot_grid [[buffer(2)]],
                                        constant uint4 &dims [[buffer(4)]],
                                        device const float *masks [[buffer(5)]],
                                        constant float4 &params [[buffer(6)]],
                                        device const float *lap [[buffer(8)]],
                                        uint gid [[thread_position_in_grid]])
{
  const uint grid_size = dims.x, grid_area = dims.y, slots = dims.z;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  const uint x = offset % grid_size, y = offset / grid_size;
  if (x == 0u || y == 0u || x == grid_size - 1u || y == grid_size - 1u) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + offset;
  surface_second(
      positions, scratch, masks, lap, vert, gid, inner_average(lap, vert, grid_size), params);
}

kernel void grids_filter_surface_second_band(device float *positions [[buffer(0)]],
                                             device const float *scratch [[buffer(1)]],
                                             device const uint *verts [[buffer(2)]],
                                             device const uint *outs [[buffer(3)]],
                                             device const uint *nbr_first [[buffer(4)]],
                                             device const uint *nbrs [[buffer(5)]],
                                             constant uint &count [[buffer(6)]],
                                             device const float *masks [[buffer(7)]],
                                             constant float4 &params [[buffer(8)]],
                                             device const float *lap [[buffer(10)]],
                                             uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  surface_second(positions,
                 scratch,
                 masks,
                 lap,
                 verts[i],
                 outs[i],
                 band_average(lap, nbrs, nbr_first[i], nbr_first[i + 1u]),
                 params);
}

/* Sharpen's detail directions (#calc_smooth_translations): a vertex's neighbor average (as
 * #average_data_grids) minus its position, into `detail` (per grid vertex). Off the grid's edges. */
kernel void grids_detail_directions(device const float *positions [[buffer(0)]],
                                    device float *detail [[buffer(1)]],
                                    device const uint *slot_grid [[buffer(2)]],
                                    constant uint4 &dims [[buffer(4)]],
                                    uint gid [[thread_position_in_grid]])
{
  const uint grid_size = dims.x, grid_area = dims.y, slots = dims.z;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  const uint x = offset % grid_size, y = offset / grid_size;
  if (x == 0u || y == 0u || x == grid_size - 1u || y == grid_size - 1u) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + offset;
  const float3 d = inner_average(positions, vert, grid_size) - load3(positions, vert);
  detail[vert * 3u] = d.x;
  detail[vert * 3u + 1u] = d.y;
  detail[vert * 3u + 2u] = d.z;
}

/* #grids_detail_directions on the grid edges (#grids_filter_smooth_band's lists). */
kernel void grids_detail_directions_band(device const float *positions [[buffer(0)]],
                                         device float *detail [[buffer(1)]],
                                         device const uint *verts [[buffer(2)]],
                                         device const uint *nbr_first [[buffer(4)]],
                                         device const uint *nbrs [[buffer(5)]],
                                         constant uint &count [[buffer(6)]],
                                         uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint vert = verts[i];
  const float3 d = band_average(positions, nbrs, nbr_first[i], nbr_first[i + 1u]) -
                   load3(positions, vert);
  detail[vert * 3u] = d.x;
  detail[vert * 3u + 1u] = d.y;
  detail[vert * 3u + 2u] = d.z;
}

/* Mesh Filter Relax on multires (F6; #calc_relaxed_translations_grids with no mesh boundaries and
 * no face-set filtering): the neighbors' average (#average_positions: each times 1 / count) moved
 * onto the vertex's plane (#translation_to_plane, through #closest_to_plane_v3), times 1 - mask
 * times the strength clamped to [0, 1]. A vertex with 2 neighbors or fewer stays. */
static float3 relax_moved(const float3 position,
                          const float3 normal,
                          const float3 average,
                          const float factor)
{
  const float side = dot(normal, average) + -dot(normal, position);
  const float3 close = average + normal * (-side / dot(normal, normal));
  return position + (close - position) * factor;
}

static float relax_factor(device const float *masks, const uint vert, const float2 strength_mask)
{
  float factor = strength_mask.y != 0.0f ? 1.0f - masks[vert] : 1.0f;
  factor *= strength_mask.x;
  return factor < 0.0f ? 0.0f : (1.0f < factor ? 1.0f : factor);
}

/* Relax for a grid vertex off the grid's edges (its four neighbors), into `scratch` as
 * #grids_filter_smooth. */
kernel void grids_filter_relax(device const float *positions [[buffer(0)]],
                               device float *scratch [[buffer(1)]],
                               device const uint *slot_grid [[buffer(2)]],
                               constant uint4 &dims [[buffer(4)]],
                               device const float *masks [[buffer(5)]],
                               constant float2 &strength_mask [[buffer(6)]],
                               device const float *normals [[buffer(7)]],
                               uint gid [[thread_position_in_grid]])
{
  const uint grid_size = dims.x, grid_area = dims.y, slots = dims.z;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  const uint x = offset % grid_size, y = offset / grid_size;
  if (x == 0u || y == 0u || x == grid_size - 1u || y == grid_size - 1u) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + offset;
  const float3 position = load3(positions, vert);
  float3 moved = position;
  const float factor = relax_factor(masks, vert, strength_mask);
  if (factor != 0.0f) {
    float3 average = float3(0.0f);
    average += load3(positions, vert - grid_size) * 0.25f;
    average += load3(positions, vert + grid_size) * 0.25f;
    average += load3(positions, vert - 1u) * 0.25f;
    average += load3(positions, vert + 1u) * 0.25f;
    moved = relax_moved(position, load3(normals, vert), average, factor);
  }
  device float *out = scratch + (slot * grid_area + offset) * 3u;
  out[0] = moved.x;
  out[1] = moved.y;
  out[2] = moved.z;
}

/* #grids_filter_relax on the grid edges (#grids_filter_smooth_band's lists). */
kernel void grids_filter_relax_band(device const float *positions [[buffer(0)]],
                                    device float *scratch [[buffer(1)]],
                                    device const uint *verts [[buffer(2)]],
                                    device const uint *outs [[buffer(3)]],
                                    device const uint *nbr_first [[buffer(4)]],
                                    device const uint *nbrs [[buffer(5)]],
                                    constant uint &count [[buffer(6)]],
                                    device const float *masks [[buffer(7)]],
                                    constant float2 &strength_mask [[buffer(8)]],
                                    device const float *normals [[buffer(9)]],
                                    uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint vert = verts[i];
  const float3 position = load3(positions, vert);
  float3 moved = position;
  const uint first = nbr_first[i], last = nbr_first[i + 1u];
  const float factor = relax_factor(masks, vert, strength_mask);
  if (factor != 0.0f && last - first > 2u) {
    const float rcp = 1.0f / float(last - first);
    float3 average = float3(0.0f);
    for (uint k = first; k < last; k++) {
      average += load3(positions, nbrs[k]) * rcp;
    }
    moved = relax_moved(position, load3(normals, vert), average, factor);
  }
  device float *out = scratch + outs[i] * 3u;
  out[0] = moved.x;
  out[1] = moved.y;
  out[2] = moved.z;
}

/* Mask Filter Sharpen, Grow and Shrink on multires (F6; #sharpen_mask_grids, #grow_mask_grids,
 * #shrink_mask_grids). `mode` 1: Sharpen, from the neighbors' average (#average_data_grids: none
 * gives 0) as #sharpen_masks; 2: Grow, the largest of the vertex's and its neighbors' masks; 3:
 * Shrink, the smallest. */
static float mask_filter_value(const uint mode,
                               const float old_mask,
                               const float sum,
                               const float n,
                               const float lowest,
                               const float highest)
{
  if (mode == 2u) {
    return highest;
  }
  if (mode == 3u) {
    return lowest;
  }
  float val = n == 0.0f ? 0.0f : sum / n;
  float mask = old_mask;
  val -= mask;
  if (mask > 0.5f) {
    mask += 0.05f;
  }
  else {
    mask -= 0.05f;
  }
  mask += val / 2.0f;
  return mask < 0.0f ? 0.0f : (1.0f < mask ? 1.0f : mask);
}

/* #mask_filter_value for a grid vertex off the grid's edges (its four neighbors in
 * #BKE_subdiv_ccg_neighbor_coords_get's order), into `out` as #grids_mask_smooth. `dims.w`: the
 * mode. */
kernel void grids_mask_filter(device const float *masks [[buffer(0)]],
                              device float *out [[buffer(1)]],
                              device const uint *slot_grid [[buffer(2)]],
                              device const uint *slot_out [[buffer(3)]],
                              constant uint4 &dims [[buffer(4)]],
                              uint gid [[thread_position_in_grid]])
{
  const uint grid_size = dims.x, grid_area = dims.y, slots = dims.z;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  const uint x = offset % grid_size, y = offset / grid_size;
  if (x == 0u || y == 0u || x == grid_size - 1u || y == grid_size - 1u) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + offset;
  const float old_mask = masks[vert];
  const uint n[4] = {vert - grid_size, vert + grid_size, vert - 1u, vert + 1u};
  float sum = 0.0f;
  float lowest = old_mask, highest = old_mask;
  for (uint k = 0u; k < 4u; k++) {
    const float m = masks[n[k]];
    sum += m;
    /* As std::min(m, lowest) and std::max(m, highest), ties included. */
    lowest = lowest < m ? lowest : m;
    highest = m < highest ? highest : m;
  }
  out[slot_out[slot] + offset] = mask_filter_value(dims.w, old_mask, sum, 4.0f, lowest, highest);
}

/* #grids_mask_filter for the vertices on grid edges (#grids_mask_smooth_band's lists). */
kernel void grids_mask_filter_band(device const float *masks [[buffer(0)]],
                                   device float *out [[buffer(1)]],
                                   device const uint *verts [[buffer(2)]],
                                   device const uint *outs [[buffer(3)]],
                                   device const uint *nbr_first [[buffer(4)]],
                                   device const uint *nbrs [[buffer(5)]],
                                   constant uint &count [[buffer(6)]],
                                   constant uint &mode [[buffer(7)]],
                                   uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint first = nbr_first[i], last = nbr_first[i + 1u];
  const float old_mask = masks[verts[i]];
  float sum = 0.0f;
  float lowest = old_mask, highest = old_mask;
  for (uint k = first; k < last; k++) {
    const float m = masks[nbrs[k]];
    sum += m;
    /* As std::min(m, lowest) and std::max(m, highest), ties included. */
    lowest = lowest < m ? lowest : m;
    highest = m < highest ? highest : m;
  }
  out[outs[i]] = mask_filter_value(mode, old_mask, sum, float(last - first), lowest, highest);
}

/* Mask Filter Increase / Decrease Contrast on multires (F6; #mask_increase_contrast,
 * #mask_decrease_contrast): `gain * mask + offset` clamped to [0, 1] (as std::clamp), `dims.w`
 * times, for every vertex of the slots' grids, into `out` as #grids_mask_smooth. A step needs only
 * the vertex's own mask, so a run's iterations are made here back to back; a mask the step leaves
 * as it is stays so in every later step. */
kernel void grids_mask_contrast(device const float *masks [[buffer(0)]],
                                device float *out [[buffer(1)]],
                                device const uint *slot_grid [[buffer(2)]],
                                device const uint *slot_out [[buffer(3)]],
                                constant uint4 &dims [[buffer(4)]],
                                constant float2 &gain_offset [[buffer(5)]],
                                uint gid [[thread_position_in_grid]])
{
  const uint grid_area = dims.y, slots = dims.z, iterations = dims.w;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint offset = gid - slot * grid_area;
  float mask = masks[slot_grid[slot] * grid_area + offset];
  for (uint k = 0u; k < iterations; k++) {
    const float next = gain_offset.x * mask + gain_offset.y;
    const float clamped = next < 0.0f ? 0.0f : (1.0f < next ? 1.0f : next);
    const bool same = clamped == mask;
    mask = clamped;
    if (same) {
      break;
    }
  }
  out[slot_out[slot] + offset] = mask;
}

/* Mesh Filter Erase Displacement on multires (F6; #calc_erase_displacement_filter): every vertex
 * of the slots' grids toward its place on the limit surface (`limit`, 3 floats per grid vertex),
 * by 1 - mask times the strength clamped to [-1, 1]. A vertex needs only its own data, so it is
 * written where it is. */
kernel void grids_filter_erase_displacement(device float *positions [[buffer(0)]],
                                            device const float *limit [[buffer(1)]],
                                            device const uint *slot_grid [[buffer(2)]],
                                            constant uint4 &dims [[buffer(4)]],
                                            device const float *masks [[buffer(5)]],
                                            constant float &strength [[buffer(6)]],
                                            uint gid [[thread_position_in_grid]])
{
  const uint grid_area = dims.y, slots = dims.z, use_mask = dims.w;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + (gid - slot * grid_area);
  float factor = use_mask != 0u ? 1.0f - masks[vert] : 1.0f;
  factor *= strength;
  factor = factor < -1.0f ? -1.0f : (1.0f < factor ? 1.0f : factor);
  const float3 position = load3(positions, vert);
  float3 translation = load3(limit, vert) - position;
  translation *= factor;
  const float3 moved = position + translation;
  positions[vert * 3u] = moved.x;
  positions[vert * 3u + 1u] = moved.y;
  positions[vert * 3u + 2u] = moved.z;
}

/* Mesh Filter Relax Face Sets on multires (F6; #calc_relax_face_sets_filter), the vertices on grid
 * edges (#grids_filter_smooth_band's lists). `unique[i]`: whether band vertex i has one face set
 * around it (#face_set::vert_has_unique_face_set); `nbr_unique[k]`: the same for neighbor k. Only
 * grid-edge vertices can lie between face sets (inside a grid there is one base face).
 * `mode` 0, the whole-mesh step (every third): a vertex between face sets stays, the others relax
 * as #grids_filter_relax_band. `mode` 1, the face sets' step: only a vertex between face sets
 * moves, toward the average of its neighbors that are between face sets too (none: it stays). A
 * vertex with 2 neighbors or fewer stays (counted before any is left out). */
kernel void grids_filter_relax_fs_band(device const float *positions [[buffer(0)]],
                                       device float *scratch [[buffer(1)]],
                                       device const uint *verts [[buffer(2)]],
                                       device const uint *outs [[buffer(3)]],
                                       device const uint *nbr_first [[buffer(4)]],
                                       device const uint *nbrs [[buffer(5)]],
                                       constant uint &count [[buffer(6)]],
                                       device const float *masks [[buffer(7)]],
                                       constant float2 &strength_mask [[buffer(8)]],
                                       device const float *normals [[buffer(9)]],
                                       device const uchar *unique [[buffer(10)]],
                                       device const uchar *nbr_unique [[buffer(11)]],
                                       constant uint &mode [[buffer(12)]],
                                       uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint vert = verts[i];
  const float3 position = load3(positions, vert);
  float3 moved = position;
  const uint first = nbr_first[i], last = nbr_first[i + 1u];
  const float factor = relax_factor(masks, vert, strength_mask);
  const bool is_unique = unique[i] != 0;
  if (factor != 0.0f && is_unique == (mode == 0u) && last - first > 2u) {
    uint kept = last - first;
    if (mode != 0u) {
      kept = 0u;
      for (uint k = first; k < last; k++) {
        kept += nbr_unique[k] != 0 ? 0u : 1u;
      }
    }
    if (kept > 0u) {
      const float rcp = 1.0f / float(kept);
      float3 average = float3(0.0f);
      for (uint k = first; k < last; k++) {
        if (mode == 0u || nbr_unique[k] == 0) {
          average += load3(positions, nbrs[k]) * rcp;
        }
      }
      moved = relax_moved(position, load3(normals, vert), average, factor);
    }
  }
  device float *out = scratch + outs[i] * 3u;
  out[0] = moved.x;
  out[1] = moved.y;
  out[2] = moved.z;
}

/* #grids_filter_apply for the grid-edge vertices alone (#grids_filter_relax_fs_band's face sets'
 * step moves no other): band vertex i from `scratch` at `outs[i]`. */
kernel void grids_filter_apply_band(device float *positions [[buffer(0)]],
                                    device const float *scratch [[buffer(1)]],
                                    device const uint *verts [[buffer(2)]],
                                    device const uint *outs [[buffer(3)]],
                                    constant uint &count [[buffer(6)]],
                                    uint i [[thread_position_in_grid]])
{
  if (i >= count) {
    return;
  }
  const uint vert = verts[i];
  device const float *src = scratch + outs[i] * 3u;
  positions[vert * 3u] = src[0];
  positions[vert * 3u + 1u] = src[1];
  positions[vert * 3u + 2u] = src[2];
}
)MSL";

/* Pose on multires (`sculpt_pose.cc`, #calc_grids; brushes): after #POSE_GPU_MSL. Every tile of the
 * nodes; each vertex's translation from its original position (the node's undo copy), times its
 * factor (1 - mask, times auto-masking), then as #reset_translations_to_original and
 * #apply_translations: `position += translation - (position - original)`. The segments' weights
 * (by the grid vertex index) at buffers 20.., the matrices at 8, their count at 9. */
const char *pose_kernel_source = R"MSL(
kernel void grids_pose(device float *positions [[buffer(0)]],
                       device const float *masks [[buffer(2)]],
                       device const uint2 *tiles [[buffer(3)]],
                       constant Params &p [[buffer(4)]],
                       device const float *orig_positions [[buffer(6)]],
                       device const int *node_grids [[buffer(7)]],
                       constant float *pose_matrices [[buffer(8)]],
                       constant int &pose_segments [[buffer(9)]],
                       device const float *automask [[buffer(10)]],
                       device const float *w0 [[buffer(20)]],
                       device const float *w1 [[buffer(21)]],
                       device const float *w2 [[buffer(22)]],
                       device const float *w3 [[buffer(23)]],
                       device const float *w4 [[buffer(24)]],
                       device const float *w5 [[buffer(25)]],
                       device const float *w6 [[buffer(26)]],
                       device const float *w7 [[buffer(27)]],
                       uint3 group [[threadgroup_position_in_grid]],
                       uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint orig_vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, orig_vert)) {
    return;
  }
  const uint vert = uint(node_grids[tile.x]) * uint(p.grid_area) + uint(y * p.grid_size + x);
  device const float *weight_arrays[8] = {w0, w1, w2, w3, w4, w5, w6, w7};
  float weights[8];
  for (int k = 0; k < pose_segments; k++) {
    weights[k] = weight_arrays[k][vert];
  }
  const float3 orig = load3(orig_positions, orig_vert);
  float3 translation = pose_translation(pose_matrices, pose_segments, orig, weights);
  float factor = p.use_mask ? 1.0f - masks[vert] : 1.0f;
  if (p.use_automask != 0) {
    factor *= automask[vert];
  }
  translation = translation * factor;
  const float3 position = load3(positions, vert);
  const float3 prev_translation = position - orig;
  translation -= prev_translation;
  positions[vert * 3] = position.x + translation.x;
  positions[vert * 3 + 1] = position.y + translation.y;
  positions[vert * 3 + 2] = position.z + translation.z;
}

/* Mask brush on multires (`mask.cc`, #calc_grids; brushes): the dab's factor (hidden 0, front face,
 * distance, hardness, curve, auto-masking, texture; not the mask itself: `use_mask` is 0), then
 * #apply_factors on the mask or its inverse (strength > 0: adding) and #clamp_mask. */
kernel void grids_mask_brush(device const float *positions [[buffer(0)]],
                             device const float *normals [[buffer(1)]],
                             device float *masks [[buffer(2)]],
                             device const uint2 *tiles [[buffer(3)]],
                             constant Params &p [[buffer(4)]],
                             constant float *lut [[buffer(5)]],
                             device const float *automask [[buffer(10)]],
                             device const uchar *tex_pixels [[buffer(18)]],
                             uint3 group [[threadgroup_position_in_grid]],
                             uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  const float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels);
  const float mask = masks[vert];
  const float current = p.strength > 0.0f ? 1.0f - mask : mask;
  float new_mask = mask + factor * current * p.strength;
  new_mask = clamp(new_mask, 0.0f, 1.0f);
  masks[vert] = new_mask;
}

/* Draw Face Sets on multires (`draw_face_sets.cc`, #calc_grids; brushes): the dab's factor (hidden
 * and masked 0, front face, distance, hardness, curve, auto-masking, texture), times the strength;
 * over #FACE_SET_MIN_FADE, the vertex's base face gets the face set. Every such vertex writes the
 * same value, so the writes' order doesn't matter. The grids' faces at 8, the face sets at 9. */
kernel void grids_face_set_brush(device const float *positions [[buffer(0)]],
                                 device const float *normals [[buffer(1)]],
                                 device const float *masks [[buffer(2)]],
                                 device const uint2 *tiles [[buffer(3)]],
                                 constant Params &p [[buffer(4)]],
                                 constant float *lut [[buffer(5)]],
                                 device const int *grid_to_face [[buffer(8)]],
                                 device int *face_sets [[buffer(9)]],
                                 device const float *automask [[buffer(10)]],
                                 device const uchar *tex_pixels [[buffer(18)]],
                                 uint3 group [[threadgroup_position_in_grid]],
                                 uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels);
  factor = factor * p.strength;
  if (factor > 0.05f) {
    face_sets[grid_to_face[tile.x]] = p.mode;
  }
}

/* Smooth Mask brush on multires (`smooth_mask.cc`, #calc_grids; brushes), one iteration, first
 * pass: the dab's factor (hidden 0, front face, distance, hardness, curve, auto-masking; not the
 * mask: `use_mask` is 0, and the texture is off in `p`), times the iteration's strength, then the
 * texture (`tex`; #scale_factors before #calc_brush_texture_factors, the CPU's order); the average
 * of the vertex's neighbors' masks (#average_data_grids: off the grid's edges the four in
 * #neighbor_coords_inner_get's order over 4, on them #BKE_subdiv_ccg_neighbor_coords_get's over
 * their number, from the band of every grid: `band_first` / `band_nbrs`, grid g's edge vertices
 * from g * 4 * (grid_size - 1) in rows' order); #mix_new_masks, #clamp_mask; into `out` by grid
 * vertex. Every mask is read before any is written (#grids_smooth_mask_apply writes them). */
kernel void grids_smooth_mask_brush(device const float *positions [[buffer(0)]],
                                    device const float *normals [[buffer(1)]],
                                    device const float *masks [[buffer(2)]],
                                    device const uint2 *tiles [[buffer(3)]],
                                    constant Params &p [[buffer(4)]],
                                    constant float *lut [[buffer(5)]],
                                    device float *out [[buffer(6)]],
                                    device const uint *band_first [[buffer(7)]],
                                    device const uint *band_nbrs [[buffer(8)]],
                                    constant SculptTexParams &tex [[buffer(9)]],
                                    device const float *automask [[buffer(10)]],
                                    device const uchar *tex_pixels [[buffer(18)]],
                                    uint3 group [[threadgroup_position_in_grid]],
                                    uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels);
  factor = factor * p.strength;
  if (factor != 0.0f) {
    factor = factor * sculpt_texture_value(tex, tex_pixels, position);
  }
  const int gs = p.grid_size;
  float average;
  if (x > 0 && y > 0 && x < gs - 1 && y < gs - 1) {
    float sum = 0.0f;
    sum += masks[vert - uint(gs)];
    sum += masks[vert + uint(gs)];
    sum += masks[vert - 1u];
    sum += masks[vert + 1u];
    average = sum / 4.0f;
  }
  else {
    int e;
    if (y == 0) {
      e = x;
    }
    else if (y == gs - 1) {
      e = gs + 2 * (gs - 2) + x;
    }
    else {
      e = gs + 2 * (y - 1) + (x == 0 ? 0 : 1);
    }
    const uint k = tile.x * uint(4 * (gs - 1)) + uint(e);
    const uint first = band_first[k], last = band_first[k + 1u];
    float sum = 0.0f;
    for (uint i = first; i < last; i++) {
      sum += masks[band_nbrs[i]];
    }
    const float n = float(last - first);
    average = n == 0.0f ? 0.0f : sum / n;
  }
  const float mask = masks[vert];
  const float mixed = mask + (average - mask) * factor;
  out[vert] = clamp(mixed, 0.0f, 1.0f);
}

/* Erase Multires Displacement on multires (`multires_displacement_eraser.cc`, #calc_node;
 * brushes): the dab's factor (#calc_factors_common_grids: mask, hidden, front face, distance,
 * hardness, curve, auto-masking, texture) times the strength (#scale_factors), then the vertex
 * moves by its limit surface position (`limit`, the cached limit positions by grid vertex, filled
 * for the dab's grids) minus its position, times the factor (#scale_translations,
 * #apply_translations). */
kernel void grids_erase_displacement(device float *positions [[buffer(0)]],
                                     device const float *normals [[buffer(1)]],
                                     device const float *masks [[buffer(2)]],
                                     device const uint2 *tiles [[buffer(3)]],
                                     constant Params &p [[buffer(4)]],
                                     constant float *lut [[buffer(5)]],
                                     device const float *limit [[buffer(8)]],
                                     device const float *automask [[buffer(10)]],
                                     device const uchar *tex_pixels [[buffer(18)]],
                                     uint3 group [[threadgroup_position_in_grid]],
                                     uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels);
  factor = factor * p.strength;
  if (factor == 0.0f) {
    return;
  }
  float3 translation = load3(limit, vert) - position;
  translation = translation * factor;
  const float3 moved = position + translation;
  positions[vert * 3] = moved.x;
  positions[vert * 3 + 1] = moved.y;
  positions[vert * 3 + 2] = moved.z;
}

/* Blender's #math::dot and #math::normalize, in their order of operations. */
static float bl_dot(const float3 a, const float3 b)
{
  return a.x * b.x + a.y * b.y + a.z * b.z;
}
static float3 bl_normalize(const float3 v)
{
  float length = v.x * v.x + v.y * v.y + v.z * v.z;
  if (length > 1.0e-35f) {
    length = sqrt(length);
    return float3(v.x / length, v.y / length, v.z / length);
  }
  return float3(0.0f);
}

/* Blender's #BLI_hash_int_2d. */
static uint bl_rot(const uint x, const uint k)
{
  return (x << k) | (x >> (32u - k));
}
static uint bl_hash_int_2d(const uint kx, const uint ky)
{
  uint a, b, c;
  a = b = c = 0xdeadbeefu + (2u << 2) + 13u;
  a += kx;
  b += ky;
  c ^= b; c -= bl_rot(b, 14u);
  a ^= c; a -= bl_rot(c, 11u);
  b ^= a; b -= bl_rot(a, 25u);
  c ^= b; c -= bl_rot(b, 16u);
  a ^= c; a -= bl_rot(c, 4u);
  b ^= a; b -= bl_rot(a, 14u);
  c ^= b; c -= bl_rot(b, 24u);
  return c;
}

/* Mesh Filter Inflate, Scale and Random on multires (#calc_inflate_filter, #calc_scale_filter,
 * #calc_random_filter; brushes), one node: vertex `i` of the node (grid `node_grids[i / area]`)
 * moves by its original normal (Inflate, Random) or original position (Scale) from the node's undo
 * copy (`orig`, by node vertex; wrapped, not copied) times its factor: 1 - mask, times the
 * strength; Random also times a hash of its current position's bits and the seed (#randomize_factors).
 * `dims`: grid area, the node's vertices, the mode (0 Inflate, 1 Scale, 2 Random), whether there are
 * masks. Exact: a vertex reads only its own data. */
kernel void grids_filter_orig(device float *positions [[buffer(0)]],
                              device const float *orig [[buffer(1)]],
                              device const int *node_grids [[buffer(2)]],
                              constant uint4 &dims [[buffer(4)]],
                              device const float *masks [[buffer(5)]],
                              constant float &strength [[buffer(6)]],
                              constant uint &seed [[buffer(7)]],
                              uint i [[thread_position_in_grid]])
{
  const uint grid_area = dims.x, count = dims.y, mode = dims.z, use_mask = dims.w;
  if (i >= count) {
    return;
  }
  const uint slot = i / grid_area;
  const uint vert = uint(node_grids[slot]) * grid_area + (i - slot * grid_area);
  float factor = use_mask != 0u ? 1.0f - masks[vert] : 1.0f;
  factor = factor * strength;
  const float3 position = load3(positions, vert);
  if (mode == 2u) {
    const uint hash = bl_hash_int_2d(as_type<uint>(position.x), as_type<uint>(position.y)) ^
                      bl_hash_int_2d(as_type<uint>(position.z), seed);
    factor = factor * (float(hash) * 2.3283064365386963e-10f - 0.5f);
  }
  float3 translation = load3(orig, i);
  translation = translation * factor;
  const float3 moved = position + translation;
  positions[vert * 3u] = moved.x;
  positions[vert * 3u + 1u] = moved.y;
  positions[vert * 3u + 2u] = moved.z;
}

/* Mesh Filter Sphere on multires (#calc_sphere_filter, #calc_sphere_translations; brushes): every
 * vertex of the filter's grids (`slot_grid`) by the midpoint of its normalized position and its
 * negated position, times the absolute factor (1 - mask, times the strength; not clamped). Exact:
 * a vertex reads only its own data. */
kernel void grids_filter_sphere(device float *positions [[buffer(0)]],
                                device const uint *slot_grid [[buffer(2)]],
                                constant uint4 &dims [[buffer(4)]],
                                device const float *masks [[buffer(5)]],
                                constant float &strength [[buffer(6)]],
                                uint gid [[thread_position_in_grid]])
{
  const uint grid_area = dims.y, slots = dims.z, use_mask = dims.w;
  const uint slot = gid / grid_area;
  if (slot >= slots) {
    return;
  }
  const uint vert = slot_grid[slot] * grid_area + (gid - slot * grid_area);
  float factor = use_mask != 0u ? 1.0f - masks[vert] : 1.0f;
  factor = factor * strength;
  const float3 position = load3(positions, vert);
  float3 translation = (bl_normalize(position) + -position) * 0.5f;
  translation = translation * fabs(factor);
  const float3 moved = position + translation;
  positions[vert * 3u] = moved.x;
  positions[vert * 3u + 1u] = moved.y;
  positions[vert * 3u + 2u] = moved.z;
}

/* A grid vertex's flags for Relax Face Sets: bit 0 on the mesh boundary
 * (#boundary::vert_is_boundary), bit 1 one face set around it (#face_set::vert_has_unique_face_set).
 * Off the grid's edges: not a boundary, one face set; on them from `edge_flags` (by band index). */
static uint relax_vert_flags(device const uchar *edge_flags, const uint vert, const int gs,
                             const uint grid_area)
{
  const uint grid = vert / grid_area;
  const uint offset = vert - grid * grid_area;
  const int x = int(offset % uint(gs)), y = int(offset / uint(gs));
  if (x > 0 && y > 0 && x < gs - 1 && y < gs - 1) {
    return 2u;
  }
  int e;
  if (y == 0) {
    e = x;
  }
  else if (y == gs - 1) {
    e = gs + 2 * (gs - 2) + x;
  }
  else {
    e = gs + 2 * (y - 1) + (x == 0 ? 0 : 1);
  }
  return uint(edge_flags[grid * uint(4 * (gs - 1)) + uint(e)]);
}

/* The Relax Face Sets brush on multires (`relax.cc`, #do_relax_face_sets_brush_grids; brushes),
 * one call (one of its iteration strengths), first pass: the factor (hidden and masked, front face,
 * distance, hardness, curve, auto-masking; times the strength `p.strength`; then the texture, off in
 * `p`: #scale_factors before #calc_brush_texture_factors), zero where the vertex's one-face-set flag
 * equals `p.mode` (#filter_verts_with_unique_face_sets_grids); then #calc_relaxed_translations_grids
 * from the current positions: corners (2 neighbors or fewer) stay, a boundary vertex keeps its
 * boundary neighbors, with `p.mode` the neighbors with one face set go; the average (each times
 * 1 / count), the normal (a boundary vertex with 2 neighbors: #calc_boundary_normal_corner; zero:
 * stays), #translation_to_plane, times the factor. Into the slot (`group.x * 81 + local`). */
kernel void grids_relax_fs_brush(device const float *positions [[buffer(0)]],
                                 device const float *normals [[buffer(1)]],
                                 device const float *masks [[buffer(2)]],
                                 device const uint2 *tiles [[buffer(3)]],
                                 constant Params &p [[buffer(4)]],
                                 constant float *lut [[buffer(5)]],
                                 device const uchar *edge_flags [[buffer(6)]],
                                 device const uint *band_first [[buffer(7)]],
                                 device const uint *band_nbrs [[buffer(8)]],
                                 constant SculptTexParams &tex [[buffer(9)]],
                                 device const float *automask [[buffer(10)]],
                                 device float *moves [[buffer(12)]],
                                 device const uchar *tex_pixels [[buffer(18)]],
                                 uint3 group [[threadgroup_position_in_grid]],
                                 uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, vert)) {
    return;
  }
  const uint slot = group.x * 81u + local.y * 9u + local.x;
  device float *move = moves + slot * 3u;
  move[0] = 0.0f;
  move[1] = 0.0f;
  move[2] = 0.0f;
  const float3 position = load3(positions, vert);
  float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels);
  factor = factor * p.strength;
  if (factor != 0.0f) {
    factor = factor * sculpt_texture_value(tex, tex_pixels, position);
  }
  const int gs = p.grid_size;
  const uint grid_area = uint(p.grid_area);
  const uint own_flags = relax_vert_flags(edge_flags, vert, gs, grid_area);
  if (factor != 0.0f && (p.mode != 0) == ((own_flags & 2u) != 0u)) {
    factor = 0.0f;
  }
  if (factor == 0.0f) {
    return;
  }
  uint all[16];
  uint count = 0;
  if (x > 0 && y > 0 && x < gs - 1 && y < gs - 1) {
    all[0] = vert - uint(gs);
    all[1] = vert + uint(gs);
    all[2] = vert - 1u;
    all[3] = vert + 1u;
    count = 4;
  }
  else {
    int e;
    if (y == 0) {
      e = x;
    }
    else if (y == gs - 1) {
      e = gs + 2 * (gs - 2) + x;
    }
    else {
      e = gs + 2 * (y - 1) + (x == 0 ? 0 : 1);
    }
    const uint k = tile.x * uint(4 * (gs - 1)) + uint(e);
    const uint first = band_first[k], last = band_first[k + 1u];
    for (uint i = first; i < last && count < 16u; i++) {
      all[count++] = band_nbrs[i];
    }
  }
  if (count <= 2u) {
    return;
  }
  const bool is_boundary = (own_flags & 1u) != 0u;
  uint kept[16];
  uint kept_num = 0;
  for (uint i = 0; i < count; i++) {
    const uint flags = relax_vert_flags(edge_flags, all[i], gs, grid_area);
    if (is_boundary && (flags & 1u) == 0u) {
      continue;
    }
    if (p.mode != 0 && (flags & 2u) != 0u) {
      continue;
    }
    kept[kept_num++] = all[i];
  }
  if (kept_num == 0u) {
    return;
  }
  const float rcp = 1.0f / float(kept_num);
  float3 smoothed = float3(0.0f);
  for (uint i = 0; i < kept_num; i++) {
    smoothed += load3(positions, kept[i]) * rcp;
  }
  float3 normal;
  if (is_boundary && kept_num == 2u) {
    float3 sum = float3(0.0f);
    for (uint i = 0; i < kept_num; i++) {
      sum += bl_normalize(load3(positions, kept[i]) - position);
    }
    normal = bl_normalize(sum);
    if (normal.x == 0.0f && normal.y == 0.0f && normal.z == 0.0f) {
      return;
    }
  }
  else {
    normal = load3(normals, vert);
  }
  /* #plane_from_point_normal_v3, #closest_to_plane_v3. */
  const float plane_w = -bl_dot(normal, position);
  const float len_sq = bl_dot(normal, normal);
  const float side = bl_dot(smoothed, normal) + plane_w;
  const float f = -side / len_sq;
  const float3 close = float3(smoothed.x + normal.x * f,
                              smoothed.y + normal.y * f,
                              smoothed.z + normal.z * f);
  float3 translation = close - position;
  translation = translation * factor;
  move[0] = translation.x;
  move[1] = translation.y;
  move[2] = translation.z;
}

/* Smear Multires Displacement on multires (`multires_displacement_smear.cc`, #calc_node and
 * #smeared_position; brushes): the dab's factor (#calc_factors_common_grids) times the strength;
 * the smear direction by `p.mode` (#BRUSH_SMEAR_DEFORM_DRAG 0: `p.offset`, the location's move;
 * PINCH 1: the location (`p.plane`) minus the position; EXPAND 2: the other way), normalized; the
 * vertex's previous displacement (`prev`) plus each neighbor's (in
 * #BKE_subdiv_ccg_neighbor_coords_get's order: off the grid's edges the four, on them from the
 * band of every grid) weighted by how much the neighbor lies against the direction, over the
 * weights; the vertex moves toward its limit position plus that by its factor (#math::interpolate).
 * Each vertex reads only its own position. */
kernel void grids_smear_displacement(device float *positions [[buffer(0)]],
                                     device const float *normals [[buffer(1)]],
                                     device const float *masks [[buffer(2)]],
                                     device const uint2 *tiles [[buffer(3)]],
                                     constant Params &p [[buffer(4)]],
                                     constant float *lut [[buffer(5)]],
                                     device const float *limit [[buffer(6)]],
                                     device const uint *band_first [[buffer(7)]],
                                     device const uint *band_nbrs [[buffer(8)]],
                                     device const float *prev [[buffer(9)]],
                                     device const float *automask [[buffer(10)]],
                                     device const uchar *tex_pixels [[buffer(18)]],
                                     uint3 group [[threadgroup_position_in_grid]],
                                     uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels);
  factor = factor * p.strength;
  if (factor == 0.0f) {
    return;
  }
  const float3 location = float3(p.plane[0], p.plane[1], p.plane[2]);
  float3 current_disp;
  if (p.mode == 0) {
    current_disp = float3(p.offset[0], p.offset[1], p.offset[2]);
  }
  else if (p.mode == 1) {
    current_disp = location - position;
  }
  else {
    current_disp = position - location;
  }
  const float3 current_disp_norm = bl_normalize(current_disp);
  const float3 vert_limit = load3(limit, vert);
  float3 interp = load3(prev, vert);
  float weights = 1.0f;
  const int gs = p.grid_size;
  uint inner[4];
  uint first = 0u, last = 0u;
  const bool is_inner = x > 0 && y > 0 && x < gs - 1 && y < gs - 1;
  if (is_inner) {
    inner[0] = vert - uint(gs);
    inner[1] = vert + uint(gs);
    inner[2] = vert - 1u;
    inner[3] = vert + 1u;
    last = 4u;
  }
  else {
    int e;
    if (y == 0) {
      e = x;
    }
    else if (y == gs - 1) {
      e = gs + 2 * (gs - 2) + x;
    }
    else {
      e = gs + 2 * (y - 1) + (x == 0 ? 0 : 1);
    }
    const uint k = tile.x * uint(4 * (gs - 1)) + uint(e);
    first = band_first[k];
    last = band_first[k + 1u];
  }
  for (uint i = first; i < last; i++) {
    const uint neighbor = is_inner ? inner[i] : band_nbrs[i];
    const float3 vert_disp = load3(limit, neighbor) - vert_limit;
    const float3 vert_disp_norm = bl_normalize(vert_disp);
    const float d = bl_dot(current_disp_norm, vert_disp_norm);
    if (d >= 0.0f) {
      continue;
    }
    const float disp_interp = clamp(-d, 0.0f, 1.0f);
    interp += load3(prev, neighbor) * disp_interp;
    weights += disp_interp;
  }
  interp *= 1.0f / weights;
  const float3 new_co = vert_limit + interp;
  const float3 moved = position * (1.0f - factor) + new_co * factor;
  positions[vert * 3] = moved.x;
  positions[vert * 3 + 1] = moved.y;
  positions[vert * 3 + 2] = moved.z;
}

/* The average of a grid vertex's neighbors' `src` (3 floats each; #average_data_grids): off the
 * grid's edges the four in #neighbor_coords_inner_get's order over 4, on them from the band of
 * every grid over their number. */
static float3 grid_neighbor_average3(device const float *src, const uint grid, const int x,
                                     const int y, const uint vert, const int gs,
                                     device const uint *band_first, device const uint *band_nbrs)
{
  if (x > 0 && y > 0 && x < gs - 1 && y < gs - 1) {
    float3 sum = float3(0.0f);
    sum += load3(src, vert - uint(gs));
    sum += load3(src, vert + uint(gs));
    sum += load3(src, vert - 1u);
    sum += load3(src, vert + 1u);
    return sum / 4.0f;
  }
  int e;
  if (y == 0) {
    e = x;
  }
  else if (y == gs - 1) {
    e = gs + 2 * (gs - 2) + x;
  }
  else {
    e = gs + 2 * (y - 1) + (x == 0 ? 0 : 1);
  }
  const uint k = grid * uint(4 * (gs - 1)) + uint(e);
  const uint first = band_first[k], last = band_first[k + 1u];
  float3 sum = float3(0.0f);
  for (uint i = first; i < last; i++) {
    sum += load3(src, band_nbrs[i]);
  }
  const float n = float(last - first);
  return n == 0.0f ? float3(0.0f) : sum / n;
}

/* Surface Smooth on multires (`surface_smooth.cc`, #do_surface_smooth_brush_grids; brushes), over
 * every tile of the dab's nodes; a tile's 81 slots (`group.x * 81 + local`) hold its vertices'
 * factor (11), translation (12) and original position (6, the node's undo copy). First: the
 * factor once a dab (hidden and masked, front face, distance, hardness, curve, auto-masking,
 * texture; times the strength `p.strength`, clamped to [0, 1]). */
kernel void grids_ssmooth_factor(device const float *positions [[buffer(0)]],
                                 device const float *normals [[buffer(1)]],
                                 device const float *masks [[buffer(2)]],
                                 device const uint2 *tiles [[buffer(3)]],
                                 constant Params &p [[buffer(4)]],
                                 constant float *lut [[buffer(5)]],
                                 device const float *automask [[buffer(10)]],
                                 device float *factors [[buffer(11)]],
                                 device const uchar *tex_pixels [[buffer(18)]],
                                 uint3 group [[threadgroup_position_in_grid]],
                                 uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  const float3 position = load3(positions, vert);
  float factor = brush_factor(p, position, vert, normals, masks, lut, automask, tex_pixels);
  factor = factor * p.strength;
  factors[group.x * 81u + local.y * 9u + local.x] = clamp(factor, 0.0f, 1.0f);
}

/* Each iteration's Laplacian step (#surface_smooth_laplacian_step), every neighbor's position from
 * before the step: the vertex's Laplacian displacement into `laplacian` (by grid vertex: the
 * stroke's array), its move (the average minus its position, times its factor) into its slot. The
 * shape preservation (alpha) in `p.height`. */
kernel void grids_ssmooth_laplacian(device const float *positions [[buffer(0)]],
                                    device const uint2 *tiles [[buffer(3)]],
                                    constant Params &p [[buffer(4)]],
                                    device const float *orig [[buffer(6)]],
                                    device const uint *band_first [[buffer(7)]],
                                    device const uint *band_nbrs [[buffer(8)]],
                                    device float *laplacian [[buffer(9)]],
                                    device const float *factors [[buffer(11)]],
                                    device float *moves [[buffer(12)]],
                                    uint3 group [[threadgroup_position_in_grid]],
                                    uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, vert)) {
    return;
  }
  const uint slot = group.x * 81u + local.y * 9u + local.x;
  const float3 average = grid_neighbor_average3(
      positions, tile.x, x, y, vert, p.grid_size, band_first, band_nbrs);
  const float3 position = load3(positions, vert);
  const float alpha = p.height;
  const float3 weighted_o = load3(orig, slot) * alpha;
  const float3 weighted_q = position * (1.0f - alpha);
  const float3 d = weighted_o + weighted_q;
  const float3 disp = average - d;
  laplacian[vert * 3] = disp.x;
  laplacian[vert * 3 + 1] = disp.y;
  laplacian[vert * 3 + 2] = disp.z;
  float3 translation = average - position;
  translation = translation * factors[slot];
  moves[slot * 3] = translation.x;
  moves[slot * 3 + 1] = translation.y;
  moves[slot * 3 + 2] = translation.z;
}

/* The Laplacian step's moves applied (#apply_translations). */
kernel void grids_ssmooth_apply(device float *positions [[buffer(0)]],
                                device const uint2 *tiles [[buffer(3)]],
                                constant Params &p [[buffer(4)]],
                                device const float *moves [[buffer(12)]],
                                uint3 group [[threadgroup_position_in_grid]],
                                uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  const uint slot = group.x * 81u + local.y * 9u + local.x;
  const float3 moved = load3(positions, vert) + load3(moves, slot);
  positions[vert * 3] = moved.x;
  positions[vert * 3 + 1] = moved.y;
  positions[vert * 3 + 2] = moved.z;
}

/* Each iteration's displace step (#surface_smooth_displace_step): from the vertex's Laplacian
 * displacement and its neighbors' average (all made by the step before), the current vertex
 * weight (beta) in `p.depth`; the move times the factor, applied. */
kernel void grids_ssmooth_displace(device float *positions [[buffer(0)]],
                                   device const uint2 *tiles [[buffer(3)]],
                                   constant Params &p [[buffer(4)]],
                                   device const uint *band_first [[buffer(7)]],
                                   device const uint *band_nbrs [[buffer(8)]],
                                   device const float *laplacian [[buffer(9)]],
                                   device const float *factors [[buffer(11)]],
                                   uint3 group [[threadgroup_position_in_grid]],
                                   uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  const uint2 tile = tiles[group.x];
  if (!tile_vertex(p, tile, local, x, y, vert)) {
    return;
  }
  const uint slot = group.x * 81u + local.y * 9u + local.x;
  const float3 average = grid_neighbor_average3(
      laplacian, tile.x, x, y, vert, p.grid_size, band_first, band_nbrs);
  const float beta = p.depth;
  float3 b_current_vert = average * (1.0f - beta);
  b_current_vert += load3(laplacian, vert) * beta;
  float3 translation = -b_current_vert;
  translation = translation * factors[slot];
  const float3 moved = load3(positions, vert) + translation;
  positions[vert * 3] = moved.x;
  positions[vert * 3 + 1] = moved.y;
  positions[vert * 3 + 2] = moved.z;
}

/* #grids_smooth_mask_brush's second pass: the dab's vertices take their new masks. */
kernel void grids_smooth_mask_apply(device float *masks [[buffer(2)]],
                                    device const uint2 *tiles [[buffer(3)]],
                                    constant Params &p [[buffer(4)]],
                                    device const float *out [[buffer(6)]],
                                    uint3 group [[threadgroup_position_in_grid]],
                                    uint3 local [[thread_position_in_threadgroup]])
{
  int x, y;
  uint vert;
  if (!tile_vertex(p, tiles[group.x], local, x, y, vert)) {
    return;
  }
  masks[vert] = out[vert];
}
)MSL";

struct WrappedArray {
  const void *start = nullptr;
  size_t length = 0;
  /** The VM objects behind the first and last page when wrapped (#region_object): an array freed
   * and made again at the same address (leaving and entering Sculpt Mode, a level change) has new
   * ones, and must get a new buffer, never the old mapping. */
  uint64_t object_first = 0;
  uint64_t object_last = 0;
  /** The stroke (#Shared::stroke_generation) it was last checked in: within a stroke the arrays
   * stay where they are, so the check (two system calls) is made once a stroke. */
  uint64_t checked_generation = 0;
  id<MTLBuffer> buffer = nil;
};

uint64_t region_object(uintptr_t address);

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
  id<MTLComputePipelineState> clay_strips_pipeline = nil;
  id<MTLComputePipelineState> area_pipeline = nil;
  id<MTLComputePipelineState> grab_pipeline = nil;
  id<MTLComputePipelineState> normals_pipeline = nil;
  id<MTLComputePipelineState> plane_pipeline = nil;
  id<MTLComputePipelineState> layer_pipeline = nil;
  id<MTLComputePipelineState> snake_hook_pipeline = nil;
  id<MTLComputePipelineState> slide_pipeline = nil;
  id<MTLComputePipelineState> multiplane_pipeline = nil;
  id<MTLComputePipelineState> elastic_pipeline = nil;
  /* Pose (#grids_pose_brush); without it, the CPU's. */
  id<MTLComputePipelineState> pose_pipeline = nil;
  /* The Mask brush (#grids_mask_brush); without it, the CPU's. */
  id<MTLComputePipelineState> mask_brush_pipeline = nil;
  /* Draw Face Sets (#grids_face_set_brush); without it, the CPU's. */
  id<MTLComputePipelineState> face_set_brush_pipeline = nil;
  /* Erase Multires Displacement (#grids_erase_displacement_brush); without it, the CPU's. */
  id<MTLComputePipelineState> erase_displacement_pipeline = nil;
  /* Mesh Filter Sphere on multires (#grids_filter_sphere_step); without it, the CPU's. */
  id<MTLComputePipelineState> filter_sphere_pipeline = nil;
  /* Mesh Filter Inflate, Scale, Random on multires (#grids_filter_orig_step); without it, the CPU's. */
  id<MTLComputePipelineState> filter_orig_pipeline = nil;
  /* The Relax Face Sets brush (#grids_relax_face_sets_brush); without it, the CPU's. */
  id<MTLComputePipelineState> relax_fs_brush_pipeline = nil;
  /* Surface Smooth (#grids_surface_smooth_brush); without them, the CPU's. */
  id<MTLComputePipelineState> ssmooth_factor_pipeline = nil;
  id<MTLComputePipelineState> ssmooth_laplacian_pipeline = nil;
  id<MTLComputePipelineState> ssmooth_apply_pipeline = nil;
  id<MTLComputePipelineState> ssmooth_displace_pipeline = nil;
  /* Smear Multires Displacement (#grids_smear_displacement_brush); without it, the CPU's. */
  id<MTLComputePipelineState> smear_displacement_pipeline = nil;
  /* The Smooth Mask brush (#grids_smooth_mask_brush); without them, the CPU's. */
  id<MTLComputePipelineState> smooth_mask_brush_pipeline = nil;
  id<MTLComputePipelineState> smooth_mask_apply_pipeline = nil;
  id<MTLComputePipelineState> multiplane_sample_pipeline = nil;
  id<MTLComputePipelineState> add_moves_pipeline = nil;
  /* Smooth's grid-edge band on the GPU (#grids_smooth_dab); without it, the CPU's. */
  id<MTLComputePipelineState> smooth_band_pipeline = nil;
  /* Mask Filter Smooth (#grids_mask_smooth_step); without them, the CPU's. */
  id<MTLComputePipelineState> mask_smooth_pipeline = nil;
  id<MTLComputePipelineState> mask_smooth_band_pipeline = nil;
  id<MTLComputePipelineState> mask_filter_pipeline = nil;
  id<MTLComputePipelineState> mask_filter_band_pipeline = nil;
  /* Mesh Filter Smooth (#grids_filter_smooth_step); without them, the CPU's. */
  id<MTLComputePipelineState> filter_smooth_pipeline = nil;
  id<MTLComputePipelineState> filter_smooth_band_pipeline = nil;
  id<MTLComputePipelineState> filter_apply_pipeline = nil;
  id<MTLComputePipelineState> filter_relax_pipeline = nil;
  id<MTLComputePipelineState> filter_relax_band_pipeline = nil;
  /* Mesh Filter Sharpen (#grids_filter_sharpen_step); without them, the CPU's. */
  id<MTLComputePipelineState> filter_sharpen_pipeline = nil;
  id<MTLComputePipelineState> filter_sharpen_band_pipeline = nil;
  /* Mesh Filter Surface Smooth (#grids_filter_surface_smooth_step); without them, the CPU's. */
  id<MTLComputePipelineState> filter_surface_first_pipeline = nil;
  id<MTLComputePipelineState> filter_surface_first_band_pipeline = nil;
  id<MTLComputePipelineState> filter_surface_second_pipeline = nil;
  id<MTLComputePipelineState> filter_surface_second_band_pipeline = nil;
  /* Mask Filter Contrast, Mesh Filter Erase Displacement and Relax Face Sets
   * (#grids_mask_contrast_steps, #grids_filter_erase_displacement_step,
   * #grids_filter_relax_face_sets_step); without them, the CPU's. */
  id<MTLComputePipelineState> mask_contrast_pipeline = nil;
  id<MTLComputePipelineState> filter_erase_displacement_pipeline = nil;
  id<MTLComputePipelineState> filter_relax_fs_band_pipeline = nil;
  id<MTLComputePipelineState> filter_apply_band_pipeline = nil;
  /* Sharpen's detail directions (#grids_detail_directions_step); without them, the CPU's. */
  id<MTLComputePipelineState> detail_directions_pipeline = nil;
  id<MTLComputePipelineState> detail_directions_band_pipeline = nil;
  /** Surface Smooth's original positions (3 floats per vertex of the filter's grids), gathered at
   * the filter's first step, for these grids of this subdivision. */
  id<MTLBuffer> filter_orig = nil;
  const SubdivCCG *filter_orig_subdiv_ccg = nullptr;
  Vector<int> filter_orig_grids;
  /** #grids_filter_smooth_step's new positions (3 floats per vertex of the filter's grids). */
  id<MTLBuffer> filter_scratch = nil;
  /* The Smooth Mask brush's new masks by grid vertex (#grids_smooth_mask_brush). */
  id<MTLBuffer> smooth_mask_out = nil;
  id<MTLComputePipelineState> area_normal_pipeline = nil;
  /* Clay Strips' plane on the GPU (#grids_clay_strips_deferred); without it, two submissions. */
  id<MTLComputePipelineState> strip_plane_pipeline = nil;
  id<MTLComputePipelineState> cull_gate_pipeline = nil;
  id<MTLComputePipelineState> cull_pipeline = nil;
  id<MTLComputePipelineState> queued_bounds_pipeline = nil;
  id<MTLComputePipelineState> raycast_pipeline = nil;
  id<MTLComputePipelineState> ray_cull_pipeline = nil;
  /** Relax Slide's moves, all the dab's tiles at once (grown as needed). */
  id<MTLBuffer> moves_scratch = nil;
  /** Arrays wrapped for the stroke (the nodes' undo copies, mostly), by their first page: a new
   * buffer costs a GPU mapping of its pages on first use, about 12 us per MB (measured by the dense
   * session), so wrapping them every dab cost about 1 ms at level 10. Each one is checked against
   * the VM objects behind its first and last page (#wrap_for_stroke); all go at a new stroke. */
  struct StrokeWrap {
    uintptr_t length;
    uint64_t object_first;
    uint64_t object_last;
    id<MTLBuffer> buffer;
  };
  Map<uintptr_t, StrokeWrap> stroke_wraps;
  /** Counts strokes (#note_stroke); 0 before the first. */
  uint64_t stroke_generation = 0;
  /** Auto-masking's factors of a dab's vertices, by grid vertex (#fill_automask). */
  Array<float> automask_values;
  WrappedArray automask;
  /** The brush texture's pixels (the stroke's image pool holds them). */
  WrappedArray texture;
  const void *wraps_stroke = nullptr;
  id<MTLBuffer> scratch = nil;
  WrappedArray positions;
  WrappedArray normals;
  WrappedArray masks;
  /** Mask filters' new masks (F6): the same array through a filter's iterations. */
  WrappedArray mask_filter_out;
  /** Erase Displacement's limit surface positions (the filter's, through its steps). */
  WrappedArray filter_limit;
};

Shared &shared()
{
  static Shared shared;
  return shared;
}

/** The module's whole kernel source: the shared brush texture sampler first
 * (`sculpt_gpu_texture_msl.hh`), then the kernels, then Pose's shared function and its kernel
 * (`sculpt_gpu_pose.hh`). */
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
  warm_up().start(kernels_source, "multires", kernels_ready_on_main);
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
  s.offset_pipeline = pipeline(@"grids_offset");
  s.smooth_pipeline = pipeline(@"grids_smooth");
  s.apply_pipeline = pipeline(@"grids_apply_moves");
  s.bounds_pipeline = pipeline(@"grid_tile_bounds");
  s.clay_strips_pipeline = pipeline(@"grids_clay_strips");
  s.area_pipeline = pipeline(@"grids_area");
  s.grab_pipeline = pipeline(@"grids_grab");
  s.normals_pipeline = pipeline(@"grid_tile_normals");
  s.plane_pipeline = pipeline(@"grids_plane");
  s.layer_pipeline = pipeline(@"grids_layer");
  s.snake_hook_pipeline = pipeline(@"grids_snake_hook");
  s.slide_pipeline = pipeline(@"grids_slide");
  s.multiplane_pipeline = pipeline(@"grids_multiplane");
  s.elastic_pipeline = pipeline(@"grids_elastic");
  s.pose_pipeline = pipeline(@"grids_pose");
  s.mask_brush_pipeline = pipeline(@"grids_mask_brush");
  s.face_set_brush_pipeline = pipeline(@"grids_face_set_brush");
  s.smooth_mask_brush_pipeline = pipeline(@"grids_smooth_mask_brush");
  s.erase_displacement_pipeline = pipeline(@"grids_erase_displacement");
  s.filter_sphere_pipeline = pipeline(@"grids_filter_sphere");
  s.filter_orig_pipeline = pipeline(@"grids_filter_orig");
  s.relax_fs_brush_pipeline = pipeline(@"grids_relax_fs_brush");
  s.ssmooth_factor_pipeline = pipeline(@"grids_ssmooth_factor");
  s.ssmooth_laplacian_pipeline = pipeline(@"grids_ssmooth_laplacian");
  s.ssmooth_apply_pipeline = pipeline(@"grids_ssmooth_apply");
  s.ssmooth_displace_pipeline = pipeline(@"grids_ssmooth_displace");
  s.smear_displacement_pipeline = pipeline(@"grids_smear_displacement");
  s.smooth_mask_apply_pipeline = pipeline(@"grids_smooth_mask_apply");
  s.multiplane_sample_pipeline = pipeline(@"grids_multiplane_sample");
  s.add_moves_pipeline = pipeline(@"grids_add_moves");
  s.smooth_band_pipeline = pipeline(@"grids_smooth_band");
  s.mask_smooth_pipeline = pipeline(@"grids_mask_smooth");
  s.mask_smooth_band_pipeline = pipeline(@"grids_mask_smooth_band");
  s.mask_filter_pipeline = pipeline(@"grids_mask_filter");
  s.mask_filter_band_pipeline = pipeline(@"grids_mask_filter_band");
  s.filter_smooth_pipeline = pipeline(@"grids_filter_smooth");
  s.filter_smooth_band_pipeline = pipeline(@"grids_filter_smooth_band");
  s.filter_apply_pipeline = pipeline(@"grids_filter_apply");
  s.filter_relax_pipeline = pipeline(@"grids_filter_relax");
  s.filter_relax_band_pipeline = pipeline(@"grids_filter_relax_band");
  s.filter_sharpen_pipeline = pipeline(@"grids_filter_sharpen");
  s.filter_sharpen_band_pipeline = pipeline(@"grids_filter_sharpen_band");
  s.filter_surface_first_pipeline = pipeline(@"grids_filter_surface_first");
  s.filter_surface_first_band_pipeline = pipeline(@"grids_filter_surface_first_band");
  s.filter_surface_second_pipeline = pipeline(@"grids_filter_surface_second");
  s.filter_surface_second_band_pipeline = pipeline(@"grids_filter_surface_second_band");
  s.mask_contrast_pipeline = pipeline(@"grids_mask_contrast");
  s.filter_erase_displacement_pipeline = pipeline(@"grids_filter_erase_displacement");
  s.filter_relax_fs_band_pipeline = pipeline(@"grids_filter_relax_fs_band");
  s.filter_apply_band_pipeline = pipeline(@"grids_filter_apply_band");
  s.detail_directions_pipeline = pipeline(@"grids_detail_directions");
  s.detail_directions_band_pipeline = pipeline(@"grids_detail_directions_band");
  s.area_normal_pipeline = pipeline(@"grids_area_normal");
  s.strip_plane_pipeline = pipeline(@"grids_strip_plane");
  s.cull_gate_pipeline = pipeline(@"grid_cull_gate");
  /* The queue's (#DabQueue): without them, dabs aren't queued. */
  s.cull_pipeline = pipeline(@"grid_tile_cull");
  s.queued_bounds_pipeline = pipeline(@"grid_tile_bounds_queued");
  s.raycast_pipeline = pipeline(@"grid_raycast");
  s.ray_cull_pipeline = pipeline(@"grid_ray_cull");
  s.ok = s.offset_pipeline && s.smooth_pipeline && s.apply_pipeline && s.bounds_pipeline &&
         s.clay_strips_pipeline && s.area_pipeline && s.grab_pipeline && s.normals_pipeline &&
         s.plane_pipeline && s.layer_pipeline && s.snake_hook_pipeline && s.slide_pipeline &&
         s.multiplane_pipeline && s.elastic_pipeline && s.multiplane_sample_pipeline &&
         s.add_moves_pipeline && s.area_normal_pipeline;
  return s.ok;
}

/** The array as a Metal buffer without a copy, and its offset in it; nil when Metal refuses. */
id<MTLBuffer> wrap(Shared &s,
                   WrappedArray &w,
                   const void *data,
                   const size_t size,
                   size_t &r_offset,
                   const bool in_stroke = false)
{
  const uintptr_t page = vm_page_size;
  const uintptr_t start = uintptr_t(data) & ~(page - 1);
  const uintptr_t end = (uintptr_t(data) + size + page - 1) & ~(page - 1);
  /* Checked already in this stroke (`in_stroke`: the caller noted the stroke, #note_stroke). */
  if (in_stroke && w.buffer != nil && w.start == reinterpret_cast<const void *>(start) &&
      w.length == end - start && s.stroke_generation != 0 &&
      w.checked_generation == s.stroke_generation)
  {
    r_offset = uintptr_t(data) - start;
    return w.buffer;
  }
  const uint64_t object_first = region_object(start);
  const uint64_t object_last = region_object(end - 1);
  if (w.buffer == nil || w.start != reinterpret_cast<const void *>(start) ||
      w.length != end - start || object_first == 0 || w.object_first != object_first ||
      w.object_last != object_last)
  {
    w.buffer = nil;
    w.buffer = [s.device newBufferWithBytesNoCopy:reinterpret_cast<void *>(start)
                                           length:end - start
                                          options:MTLResourceStorageModeShared
                                      deallocator:nil];
    w.start = reinterpret_cast<const void *>(start);
    w.length = end - start;
    w.object_first = object_first;
    w.object_last = object_last;
  }
  w.checked_generation = in_stroke ? s.stroke_generation : 0;
  r_offset = uintptr_t(data) - start;
  return w.buffer;
}

/** The grid arrays and parameters bound for the kernels (buffers 0 to 5). */
struct Bound {
  id<MTLBuffer> positions = nil, normals = nil, masks = nil, automask = nil, texture = nil;
  size_t positions_offset = 0, normals_offset = 0, masks_offset = 0, automask_offset = 0,
         texture_offset = 0;
  Params params{};
  float lut[CURVE_LUT_SIZE];
};

/** Called with the mutex held. False when Metal refuses the arrays. */
void note_stroke(Shared &s, const StrokeCache &cache);

bool bind_grids(Shared &s,
                const SubdivCCG &subdiv_ccg,
                const StrokeCache &cache,
                const Brush *brush,
                const float3 &offset,
                const float strength,
                Bound &r_bound)
{
  note_stroke(s, cache);
  /* No brush: only positions are read (the bounds pass). */
  const bool front_face = brush && (brush->flag & BRUSH_FRONTFACE) != 0;
  const bool use_mask = brush && !subdiv_ccg.masks.is_empty();
  r_bound.positions = wrap(s,
                           s.positions,
                           subdiv_ccg.positions.data(),
                           subdiv_ccg.positions.as_span().size_in_bytes(),
                           r_bound.positions_offset,
                           true);
  r_bound.normals = (brush && !subdiv_ccg.normals.is_empty()) ? wrap(s,
                                      s.normals,
                                      subdiv_ccg.normals.data(),
                                      subdiv_ccg.normals.as_span().size_in_bytes(),
                                      r_bound.normals_offset,
                                      true) :
                                 r_bound.positions;
  r_bound.masks = use_mask ? wrap(s,
                                  s.masks,
                                  subdiv_ccg.masks.data(),
                                  subdiv_ccg.masks.as_span().size_in_bytes(),
                                  r_bound.masks_offset,
                                  true) :
                             r_bound.positions;
  if (r_bound.positions == nil || r_bound.normals == nil || r_bound.masks == nil) {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  Params &params = r_bound.params;
  for (int i = 0; i < 3; i++) {
    params.location[i] = cache.location_symm[i];
    params.offset[i] = offset[i];
    params.view_normal[i] = cache.view_normal_symm[i];
  }
  params.radius = cache.radius;
  params.hardness = cache.hardness;
  params.front_face = front_face ? 1 : 0;
  params.curve_preset = brush ? brush->curve_distance_falloff_preset : 5;
  params.grid_size = key.grid_size;
  params.grid_area = key.grid_area;
  params.tiles = bke::pbvh::grid_tiles(key.grid_size);
  params.use_mask = use_mask ? 1 : 0;
  params.lut_size = CURVE_LUT_SIZE;
  params.strength = strength;
  if (brush && eBrushCurvePreset(brush->curve_distance_falloff_preset) == BRUSH_CURVE_CUSTOM) {
    for (int i = 0; i < CURVE_LUT_SIZE; i++) {
      r_bound.lut[i] = BKE_curvemapping_evaluateF(
          brush->curve_distance_falloff, 0, float(i) / float(CURVE_LUT_SIZE - 1));
    }
  }
  return true;
}

void set_bound(id<MTLComputeCommandEncoder> encoder, Bound &bound)
{
  [encoder setBuffer:bound.positions offset:bound.positions_offset atIndex:0];
  [encoder setBuffer:bound.normals offset:bound.normals_offset atIndex:1];
  [encoder setBuffer:bound.masks offset:bound.masks_offset atIndex:2];
  [encoder setBytes:&bound.params length:sizeof(bound.params) atIndex:4];
  [encoder setBytes:bound.lut length:sizeof(bound.lut) atIndex:5];
  /* Auto-masking's factors, or anything when unused. */
  if (bound.automask != nil) {
    [encoder setBuffer:bound.automask offset:bound.automask_offset atIndex:10];
  }
  else {
    [encoder setBuffer:bound.positions offset:bound.positions_offset atIndex:10];
  }
  /* The GPU's own results (Draw's offset), or anything when unused. */
  [encoder setBuffer:bound.positions offset:bound.positions_offset atIndex:11];
  /* The brush texture's pixels, or anything when unused. */
  if (bound.texture != nil) {
    [encoder setBuffer:bound.texture offset:bound.texture_offset atIndex:18];
  }
  else {
    [encoder setBuffer:bound.positions offset:bound.positions_offset atIndex:18];
  }
}

void note_gpu_span(double start, double end);

void commit_and_wait(id<MTLCommandBuffer> command_buffer)
{
  const CFTimeInterval committed = CACurrentMediaTime();
  [command_buffer commit];
  /* A dab waits for its GPU work. Poll for up to 2 ms (a dab's start latency and work are within
   * it; a 0.2 ms poll made medium level-10 dabs pay the sleep's wake-up, 2.9 -> 3.6 ms), then
   * sleep in #waitUntilCompleted rather than spin a core that shares power with the GPU. */
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(2);
  while (command_buffer.status < MTLCommandBufferStatusCompleted &&
         std::chrono::steady_clock::now() < deadline)
  {
  }
  [command_buffer waitUntilCompleted];
  if (bke::sculpt_timing::enabled()) {
    const CFTimeInterval seen = CACurrentMediaTime();
    bke::sculpt_timing::Totals &totals = bke::sculpt_timing::g_totals;
    totals.gpu_exec_seconds += std::max(0.0,
                                        command_buffer.GPUEndTime - command_buffer.GPUStartTime);
    totals.gpu_calls++;
    totals.gpu_wait_seconds += seen - committed;
    /* GPU times are in the same host time base as #CACurrentMediaTime. */
    if (command_buffer.GPUStartTime > 0.0) {
      totals.gpu_start_latency_seconds += std::max(0.0, command_buffer.GPUStartTime - committed);
      totals.gpu_end_latency_seconds += std::max(0.0, seen - command_buffer.GPUEndTime);
      note_gpu_span(command_buffer.GPUStartTime, command_buffer.GPUEndTime);
    }
  }
  if (command_buffer.error != nil) {
    NSLog(@"SHARiT GPU sculpting: GPU work failed: %@", command_buffer.error);
  }
}

}  // namespace

namespace {

/* -------------------------------------------------------------------- */
/** \name Queued dabs (#grids_queue_wanted)
 * \{ */

/** Matches `CullParams` in the kernel source. */
struct CullParams {
  float center[3];
  float radius_sq;
  uint32_t task_count;
  uint32_t tiles_per_grid;
  uint32_t epoch;
  int32_t tiles;
  int32_t sphere_from_gpu;
  int32_t use_fringe;
};

/**
 * The stroke's queued dabs. Only the main thread touches it, but for the GPU's timing (its
 * completion handlers, under #times_mutex).
 */
struct DabQueue {
  const StrokeCache *cache = nullptr;
  Object *object = nullptr;
  /** By global tile (grid * tiles_per_grid + tile): its bounds (6 floats), current on the GPU for
   * the #owned nodes, and the dab (#epoch) that last moved it. */
  id<MTLBuffer> tile_bounds = nil;
  id<MTLBuffer> epochs = nil;
  int64_t tiles_num = 0;
  int tiles = 0;
  uint32_t epoch = 0;
  /** Tiles marked after this moved since the last drain. */
  uint32_t drained_epoch = 0;
  /** Nodes whose tile bounds the GPU keeps (in #tile_bounds). */
  BitVector<> owned;
  Vector<int> owned_nodes;
  /** By node: the #GridsNode::tile_bounds_version_ whose tile bounds #tile_bounds holds (0: none),
   * for the nodes not #owned (the ray reads every node's). */
  Array<uint64_t> synced;
  /** The last committed queued work: the queue runs in order, so waiting for it waits for all. */
  id<MTLCommandBuffer> last = nil;
  bool pending = false;
  /** The last queued Draw dab's result (the sculpt normal in its first three values), until a
   * normal computed on the CPU supersedes it. */
  id<MTLBuffer> normal_result = nil;
  /* Development (`gpu_grids_log_`): the last queued dab's dispatch sizes (#queue_encode). */
  id<MTLBuffer> last_args = nil;
  std::mutex times_mutex;
  double last_gpu_end = 0.0;
  const void *times_stroke = nullptr;
};

uint32_t as_uint_bits(const float f)
{
  uint32_t u;
  memcpy(&u, &f, sizeof(u));
  return u;
}

float from_uint_bits(const uint32_t u)
{
  float f;
  memcpy(&f, &u, sizeof(f));
  return f;
}

DabQueue &dab_queue()
{
  static DabQueue queue;
  return queue;
}

/** The GPU's time of a sculpt submission: the idle gap since the previous one in the stroke. */
void note_gpu_span(const double start, const double end)
{
  if (start <= 0.0 || end <= 0.0) {
    return;
  }
  DabQueue &q = dab_queue();
  std::lock_guard lock(q.times_mutex);
  if (q.last_gpu_end > 0.0 && start > q.last_gpu_end) {
    bke::sculpt_timing::g_totals.gpu_gap_seconds += start - q.last_gpu_end;
    bke::sculpt_timing::g_totals.gpu_gaps++;
  }
  q.last_gpu_end = std::max(q.last_gpu_end, end);
}

void queue_wait_hook(bool positions_will_change);

/**
 * Called with the mutex held, for a queued dab of `tiles` (every tile of its nodes): the GPU's
 * tile bounds of nodes it doesn't keep yet, from the nodes (their positions haven't moved since
 * the nodes' bounds were made: nothing queued moved them, and anything else drained and dropped
 * the GPU's copy first). False: not queued (the caller drains and takes its usual path).
 */
/**
 * Called with the mutex held: the queue's buffers for the stroke of `object` (made again when the
 * grids or the tree changed, the GPU's tile bounds kept otherwise: #DabQueue::synced says what they
 * hold). False when Metal refused a buffer.
 */
bool queue_stroke_ensure(Shared &s, Object &object)
{
  DabQueue &q = dab_queue();
  SculptSession &ss = *object.runtime->sculpt_session;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int tiles_side = bke::pbvh::grid_tiles(key.grid_size);
  const int64_t tiles_per_grid = int64_t(tiles_side) * tiles_side;
  const int64_t tiles_num = int64_t(subdiv_ccg.grids_num) * tiles_per_grid;
  const int64_t nodes_num = bke::object::pbvh_get(object)->nodes<bke::pbvh::GridsNode>().size();
  if (q.cache == ss.cache && q.object == &object && q.tiles_num == tiles_num &&
      q.owned.size() == nodes_num && q.tile_bounds != nil)
  {
    return true;
  }
  /* A new stroke (the last one drained at its end). */
  BLI_assert(!q.pending);
  if (q.object != &object || q.tiles_num != tiles_num || q.synced.size() != nodes_num ||
      q.tile_bounds == nil)
  {
    q.tile_bounds = [s.device newBufferWithLength:tiles_num * 6 * sizeof(float)
                                          options:MTLResourceStorageModeShared];
    q.epochs = [s.device newBufferWithLength:tiles_num * sizeof(uint32_t)
                                     options:MTLResourceStorageModeShared];
    q.synced = Array<uint64_t>(nodes_num, 0);
    if (q.tile_bounds == nil || q.epochs == nil) {
      q.tile_bounds = q.epochs = nil;
      q.cache = nullptr;
      return false;
    }
  }
  memset(q.epochs.contents, 0, tiles_num * sizeof(uint32_t));
  /* (The dev switch `gpu_queue_resync_`: every node's tile bounds copied again in a new stroke, a
   * control.) */
  if (SHARIT_DEV_SWITCH("gpu_queue_resync_")) {
    q.synced.fill(0);
  }
  q.cache = ss.cache;
  q.object = &object;
  q.tiles_num = tiles_num;
  q.tiles = tiles_side;
  q.epoch = q.drained_epoch = 0;
  q.owned.clear();
  q.owned.resize(nodes_num, false);
  q.owned_nodes.clear();
  q.normal_result = nil;
  bke::pbvh::set_gpu_work_wait(queue_wait_hook);
  return true;
}

/**
 * Called with the mutex held, for a node the GPU doesn't keep: its tile bounds into the GPU's
 * copy, unless that holds them already (#DabQueue::synced). The node's tile bounds are current
 * (their positions haven't moved since they were made: nothing queued moved them, and anything
 * else drained and dropped the GPU's ownership first). False: tiles waiting for their bounds (a
 * dab's moves not yet made into bounds, or a restore's).
 */
bool node_bounds_sync(const SubdivCCG &subdiv_ccg, const int n, bke::pbvh::GridsNode &node)
{
  DabQueue &q = dab_queue();
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int64_t tiles_per_grid = int64_t(q.tiles) * q.tiles;
  const Span<int> grids = node.grids();
  const int64_t count = int64_t(grids.size()) * tiles_per_grid;
  if (bke::pbvh::peek_grid_moved_tiles(grids, count)) {
    return false;
  }
  bke::pbvh::ensure_grid_tile_bounds(key.grid_area, subdiv_ccg.positions, node);
  if (node.tile_bounds_.size() != count) {
    return false;
  }
  if (node.tile_bounds_version_ != 0 && q.synced[n] == node.tile_bounds_version_) {
    return true;
  }
  float *gpu_bounds = static_cast<float *>(q.tile_bounds.contents);
  static_assert(sizeof(Bounds<float3>) == 6 * sizeof(float));
  for (const int i : grids.index_range()) {
    memcpy(gpu_bounds + int64_t(grids[i]) * tiles_per_grid * 6,
           &node.tile_bounds_[i * tiles_per_grid],
           tiles_per_grid * sizeof(Bounds<float3>));
  }
  q.synced[n] = node.tile_bounds_version_;
  bke::sculpt_timing::g_totals.gpu_bounds_synced++;
  return true;
}

bool queue_prepare(Shared &s, Object &object, const GridsDabTiles &tiles)
{
  DabQueue &q = dab_queue();
  SculptSession &ss = *object.runtime->sculpt_session;
  MutableSpan<bke::pbvh::GridsNode> nodes =
      bke::object::pbvh_get(object)->nodes<bke::pbvh::GridsNode>();
  if (s.cull_pipeline == nil || s.queued_bounds_pipeline == nil) {
    return false;
  }
  if (!queue_stroke_ensure(s, object)) {
    return false;
  }
  for (const int n : tiles.node_indices) {
    if (q.owned[n]) {
      continue;
    }
    if (!node_bounds_sync(*ss.subdiv_ccg, n, nodes[n])) {
      return false;
    }
    q.owned[n].set();
    q.owned_nodes.append(n);
  }
  return true;
}

/**
 * Called with the mutex held, the brush's buffers bound (#set_bound and its own): the dab's tile
 * cull, the brush pass `pipeline` over the reached tiles (an indirect dispatch: the GPU knows how
 * many), and the moved tiles' bounds, into `encoder`. False when Metal refused a buffer (nothing
 * encoded).
 */
bool queue_encode(Shared &s,
                  id<MTLComputeCommandEncoder> encoder,
                  const GridsDabTiles &tiles,
                  id<MTLComputePipelineState> pipeline,
                  const bool sphere_from_gpu = false,
                  const Span<uint32_t> fringe = {})
{
  DabQueue &q = dab_queue();
  const int64_t task_count_64 = int64_t(tiles.queue_grids.size()) * q.tiles * q.tiles;
  if (task_count_64 == 0 || task_count_64 > int64_t(UINT32_MAX)) {
    return false;
  }
  const uint32_t task_count = uint32_t(task_count_64);
  /* Both dispatch sizes (the reached tiles, the moved ones), counted by the cull. */
  const uint32_t args_init[6] = {0, 1, 1, 0, 1, 1};
  id<MTLBuffer> grids = [s.device newBufferWithBytes:tiles.queue_grids.data()
                                              length:tiles.queue_grids.size() * sizeof(uint32_t)
                                             options:MTLResourceStorageModeShared];
  id<MTLBuffer> reached = [s.device newBufferWithLength:task_count_64 * 2 * sizeof(uint32_t)
                                                options:MTLResourceStorageModePrivate];
  id<MTLBuffer> moved = [s.device newBufferWithLength:task_count_64 * sizeof(uint32_t)
                                              options:MTLResourceStorageModePrivate];
  id<MTLBuffer> args = [s.device newBufferWithBytes:args_init
                                             length:sizeof(args_init)
                                            options:MTLResourceStorageModeShared];
  if (grids == nil || reached == nil || moved == nil || args == nil) {
    return false;
  }
  /* The grids the dab may not move, and the gate a reached tile of one sets. */
  const bool use_fringe = !fringe.is_empty() && s.cull_gate_pipeline != nil;
  if (!fringe.is_empty() && !use_fringe) {
    return false;
  }
  id<MTLBuffer> fringe_buffer = nil, gate_buffer = nil;
  if (use_fringe) {
    BLI_assert(fringe.size() == tiles.queue_grids.size());
    const uint32_t gate_init = 0;
    fringe_buffer = [s.device newBufferWithBytes:fringe.data()
                                          length:fringe.size_in_bytes()
                                         options:MTLResourceStorageModeShared];
    gate_buffer = [s.device newBufferWithBytes:&gate_init
                                        length:sizeof(gate_init)
                                       options:MTLResourceStorageModeShared];
    if (fringe_buffer == nil || gate_buffer == nil) {
      return false;
    }
  }
  CullParams c{};
  for (int i = 0; i < 3; i++) {
    c.center[i] = tiles.reach_center[i];
  }
  /* As #dab_tiles_impl: a little more than the radius (the kernels test each vertex exactly). */
  c.radius_sq = tiles.reach_radius * tiles.reach_radius * (1.0f + 1e-5f) + 1e-12f;
  c.task_count = task_count;
  c.tiles_per_grid = uint32_t(q.tiles * q.tiles);
  c.epoch = ++q.epoch;
  c.tiles = q.tiles;
  /* (Buffer 11 then bound by the caller.) */
  c.sphere_from_gpu = sphere_from_gpu ? 1 : 0;
  c.use_fringe = use_fringe ? 1 : 0;
  [encoder setComputePipelineState:s.cull_pipeline];
  [encoder setBuffer:grids offset:0 atIndex:3];
  [encoder setBytes:&c length:sizeof(c) atIndex:12];
  [encoder setBuffer:q.tile_bounds offset:0 atIndex:13];
  [encoder setBuffer:q.epochs offset:0 atIndex:14];
  [encoder setBuffer:reached offset:0 atIndex:15];
  [encoder setBuffer:args offset:0 atIndex:16];
  [encoder setBuffer:moved offset:0 atIndex:19];
  [encoder setBuffer:args offset:3 * sizeof(uint32_t) atIndex:20];
  /* (Anything when unused.) */
  [encoder setBuffer:use_fringe ? fringe_buffer : grids offset:0 atIndex:21];
  [encoder setBuffer:use_fringe ? gate_buffer : args offset:0 atIndex:22];
  [encoder dispatchThreads:MTLSizeMake(task_count, 1, 1)
      threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
  if (use_fringe) {
    [encoder setComputePipelineState:s.cull_gate_pipeline];
    [encoder dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
  }
  [encoder setComputePipelineState:pipeline];
  [encoder setBuffer:reached offset:0 atIndex:3];
  [encoder dispatchThreadgroupsWithIndirectBuffer:args
                             indirectBufferOffset:0
                            threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
  q.last_args = args;
  [encoder setComputePipelineState:s.queued_bounds_pipeline];
  [encoder dispatchThreadgroupsWithIndirectBuffer:args
                             indirectBufferOffset:3 * sizeof(uint32_t)
                            threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
  return true;
}

/** Commits a queued dab's command buffer without waiting. */
void queue_commit(id<MTLCommandBuffer> command_buffer)
{
  DabQueue &q = dab_queue();
  if (bke::sculpt_timing::enabled()) {
    [command_buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
      note_gpu_span(done.GPUStartTime, done.GPUEndTime);
      DabQueue &queue = dab_queue();
      std::lock_guard lock(queue.times_mutex);
      bke::sculpt_timing::g_totals.gpu_exec_seconds += std::max(
          0.0, done.GPUEndTime - done.GPUStartTime);
    }];
    bke::sculpt_timing::g_totals.gpu_calls++;
    bke::sculpt_timing::g_totals.gpu_queued++;
    bke::sculpt_timing::g_totals.gpu_dabs++;
  }
  [command_buffer commit];
  q.last = command_buffer;
  q.pending = true;
}

/** Waits for the queue and completes its dabs (see #grids_queue_drain). */
void queue_drain(const bool positions_will_change)
{
  DabQueue &q = dab_queue();
  if (q.pending) {
    const CFTimeInterval waited = CACurrentMediaTime();
    [q.last waitUntilCompleted];
    if (bke::sculpt_timing::enabled()) {
      bke::sculpt_timing::g_totals.gpu_wait_seconds += CACurrentMediaTime() - waited;
    }
    if (q.last.error != nil) {
      NSLog(@"SHARiT GPU sculpting: queued GPU work failed: %@", q.last.error);
    }
    q.last = nil;
    q.pending = false;
    Object &object = *q.object;
    SculptSession *ss = object.runtime->sculpt_session;
    bke::pbvh::Tree *pbvh = bke::object::pbvh_get(object);
    if (ss != nullptr && ss->subdiv_ccg != nullptr && pbvh != nullptr &&
        pbvh->type() == bke::pbvh::Type::Grids)
    {
      bke::sculpt_timing::Scope bounds_timing(bke::sculpt_timing::GpuBounds);
      bke::sharit_damage::Scope damage_scope(object);
      MutableSpan<bke::pbvh::GridsNode> nodes = pbvh->nodes<bke::pbvh::GridsNode>();
      const int64_t tiles_per_grid = int64_t(q.tiles) * q.tiles;
      const uint32_t *epochs = static_cast<const uint32_t *>(q.epochs.contents);
      const float *gpu_bounds = static_cast<const float *>(q.tile_bounds.contents);
      const uint32_t since = q.drained_epoch;
      const bool full_normals = SHARIT_DEV_SWITCH("gpu_queue_full_normals_");
      Array<bool> moved_nodes(q.owned_nodes.size(), false);
      threading::parallel_for(q.owned_nodes.index_range(), 1, [&](const IndexRange range) {
        for (const int64_t k : range) {
          bke::pbvh::GridsNode &node = nodes[q.owned_nodes[k]];
          const Span<int> grids = node.grids();
          BitVector<> moved(grids.size() * tiles_per_grid, false);
          Vector<int64_t> node_tiles;
          Vector<float> bounds;
          for (const int i : grids.index_range()) {
            const int64_t base = int64_t(grids[i]) * tiles_per_grid;
            for (const int64_t t : IndexRange(tiles_per_grid)) {
              if (epochs[base + t] > since) {
                moved[i * tiles_per_grid + t].set();
                node_tiles.append(i * tiles_per_grid + t);
                bounds.extend(Span<float>(gpu_bounds + (base + t) * 6, 6));
              }
            }
          }
          if (node_tiles.is_empty()) {
            /* As #finish_complete and the unqueued brushes, which tag every node of the dab's
             * node mask: a node the dabs reached no tile of still gets its normals made, in no
             * tile of its own, which stitches its grids' edges to the moved grids next to them.
             * (Without it, the next stroke's undo push stored those edges' stale normals as its
             * original ones: brushes.md, 11-17.) */
            bke::pbvh::record_grid_moved_tiles(grids, BitVector<>(moved.size(), false));
            moved_nodes[k] = true;
            continue;
          }
          /* As #finish_complete. (The dev switch `gpu_queue_full_normals_`: no record, so the
           * nodes' normals are all made again, a control.) */
          if (!full_normals) {
            bke::pbvh::record_grid_moved_tiles(grids, std::move(moved));
          }
          if (node.tile_bounds_.size() == int64_t(grids.size()) * tiles_per_grid) {
            bke::pbvh::set_grid_tile_bounds(node, node_tiles, bounds);
          }
          else {
            const CCGKey key = BKE_subdiv_ccg_key_top_level(*ss->subdiv_ccg);
            bke::pbvh::update_node_bounds_grids(key.grid_area, ss->subdiv_ccg->positions, node);
          }
          /* (The GPU's copy holds what the node now has: its bounds of these positions.) */
          if (q.synced.size() == nodes.size()) {
            q.synced[q.owned_nodes[k]] = node.tile_bounds_version_;
          }
          moved_nodes[k] = true;
        }
      });
      Vector<int> moved_indices;
      for (const int64_t k : q.owned_nodes.index_range()) {
        if (moved_nodes[k]) {
          moved_indices.append(q.owned_nodes[k]);
        }
      }
      if (bke::pbvh::sculpt_debug_verify()) {
        /* (Development: what this drain hands to the normals, `sculpt_verify_`.) */
        int64_t tiles_marked = 0;
        for (int64_t t = 0; t < q.tiles_num; t++) {
          tiles_marked += epochs[t] > since ? 1 : 0;
        }
        std::string nodes_text;
        for (const int n : moved_indices) {
          nodes_text += " " + std::to_string(n);
        }
        char line[512];
        snprintf(line,
                 sizeof(line),
                 "drain: positions_will_change %d, owned %lld, tagged %lld, tiles marked %lld (epochs "
                 "%u..%u), nodes%s",
                 int(positions_will_change),
                 (long long)q.owned_nodes.size(),
                 (long long)moved_indices.size(),
                 (long long)tiles_marked,
                 since,
                 q.epoch,
                 nodes_text.substr(0, 300).c_str());
        bke::pbvh::sculpt_debug_log(line);
      }
      /* In the order the queue first took the nodes: #IndexMask::from_indices needs them sorted
       * (unsorted, nodes were dropped from the tag and kept stale normals: brushes.md 11-17). */
      std::sort(moved_indices.begin(), moved_indices.end());
      if (!moved_indices.is_empty()) {
        IndexMaskMemory memory;
        pbvh->tag_positions_changed(IndexMask::from_indices(moved_indices.as_span(), memory));
        pbvh->flush_bounds_to_parents();
      }
      /* The last queued Draw dab's sculpt normal, as #grids_draw_deferred sets it. */
      if (q.normal_result != nil && ss->cache == q.cache && ss->cache != nullptr) {
        const float *result = static_cast<const float *>(q.normal_result.contents);
        ss->cache->sculpt_normal = float3(result[0], result[1], result[2]);
        ss->cache->sculpt_normal_symm = ss->cache->sculpt_normal;
      }
    }
    q.normal_result = nil;
    q.drained_epoch = q.epoch;
  }
  if (positions_will_change && !q.owned_nodes.is_empty()) {
    q.owned.fill(false);
    q.owned_nodes.clear();
  }
}

void queue_wait_hook(const bool positions_will_change)
{
  queue_drain(positions_will_change);
}

/** \} */

}  // namespace

bool grids_dab_tiles(const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const IndexMask &node_mask,
                     const bool with_edge_verts,
                     GridsDabTiles &r_tiles)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  return grids_dab_tiles(sd,
                         object,
                         brush,
                         node_mask,
                         ss.cache->location_symm,
                         ss.cache->radius,
                         with_edge_verts,
                         r_tiles);
}

/**
 * Development log (`Documents/gpu_sculpt_off_` aside): with the switch `gpu_grids_log_` "on", each
 * multires dab the GPU declines appends a line saying why to `Documents/gpu_grids_log.txt`. Returns
 * false, for `return declined(...)`.
 */
static bool declined(const char *why, const int64_t value = -1)
{
  if (!SHARIT_DEV_SWITCH("gpu_grids_log_")) {
    return false;
  }
  static std::mutex log_mutex;
  std::lock_guard lock(log_mutex);
  @autoreleasepool {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
        firstObject];
    if (FILE *f = fopen([[docs stringByAppendingPathComponent:@"gpu_grids_log.txt"] UTF8String],
                        "a"))
    {
      fprintf(f, "%.3f declined: %s %lld\n", CFAbsoluteTimeGetCurrent(), why, (long long)value);
      fclose(f);
    }
  }
  return false;
}

/**
 * #grids_dab_tiles. With `orig_bounds` (each node's original tile bounds), the tiles are chosen at
 * the original positions and a task's grid is the grid's place in its node.
 */
static bool dab_tiles_select(const Sculpt &sd,
                             Object &object,
                             const Brush &brush,
                             const IndexMask &node_mask,
                             const float3 &reach_center,
                             const float reach_radius,
                             const bool with_edge_verts,
                             const Span<Span<Bounds<float3>>> orig_bounds,
                             const bool queue,
                             GridsDabTiles &r_tiles)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_")) {
    return declined("switch off");
  }
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr) {
    return declined("no cache or subdiv_ccg");
  }
  const StrokeCache &cache = *ss.cache;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;

  /* What the kernels don't do yet: the CPU path takes these dabs. */
  if ((cache.automasking && !r_tiles.allow_automask) ||
      eBrushFalloffShape(brush.falloff_shape) != PAINT_FALLOFF_SHAPE_SPHERE)
  {
    return declined("automasking/falloff shape");
  }
  if (const MTex *mtex = BKE_brush_mask_texture_get(&brush, PaintMode::Sculpt)) {
    if (mtex->tex && !r_tiles.allow_texture) {
      return declined("texture");
    }
  }
  if (cache.vc && RV3D_CLIPPING_ENABLED(cache.vc->v3d, cache.vc->rv3d)) {
    return declined("clipping region");
  }
  if ((sd.flags & (SCULPT_LOCK_X | SCULPT_LOCK_Y | SCULPT_LOCK_Z)) ||
      cache.mirror_modifier_clip.flag != 0)
  {
    return declined("axis lock/mirror clip");
  }
  /* Hidden vertices: the kernels don't skip them, so a dab reaching a grid with any is declined
   * below. (The hidden array alone says nothing: it can exist with nothing hidden, e.g. made from a
   * stored all-visible `.hide_poly`.) */
  if ((brush.flag & BRUSH_FRONTFACE) && subdiv_ccg.normals.is_empty()) {
    return declined("front face without normals");
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size = key.grid_size;
  const int tiles = bke::pbvh::grid_tiles(grid_size);
  if (tiles < 1 || tiles > 0xffff) {
    return declined("tile count");
  }

  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  MutableSpan<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  r_tiles.node_indices.reinitialize(node_mask.size());
  node_mask.to_indices(r_tiles.node_indices.as_mutable_span());
  const int64_t nodes_num = r_tiles.node_indices.size();
  if (queue) {
    /* Queued: every tile of the nodes; the GPU picks the reached ones from its own (current) tile
     * bounds and records the moved ones (#queue_encode). The nodes' bounds here may be a queued
     * dab behind. */
    const BitGroupVector<> &hidden = subdiv_ccg.grid_hidden;
    const int tiles_per_grid_q = tiles * tiles;
    r_tiles.tasks.clear();
    r_tiles.queue_grids.clear();
    r_tiles.node_first.reinitialize(nodes_num + 1);
    r_tiles.node_first[0] = 0;
    r_tiles.node_moved.reinitialize(0);
    r_tiles.node_edge_verts.reinitialize(0);
    for (const int k : IndexRange(nodes_num)) {
      const Span<int> grids = nodes[r_tiles.node_indices[k]].grids();
      for (const int grid : grids) {
        if (!hidden.is_empty() && bits::any_bit_set(hidden[grid])) {
          return declined("hidden vertices");
        }
        r_tiles.queue_grids.append(uint32_t(grid));
      }
      r_tiles.node_first[k + 1] = r_tiles.node_first[k] + int64_t(grids.size()) * tiles_per_grid_q;
    }
    r_tiles.reach_center = reach_center;
    r_tiles.reach_radius = reach_radius;
    r_tiles.queued = !r_tiles.queue_grids.is_empty();
    if (r_tiles.queued) {
      /* SHARiT (F3): the frame doesn't wait for queued dabs, so the dab's sphere, widened by a
       * tile, goes in the damage now (its tiles come again when the queue drains). */
      float pad = 0.0f;
      for (const int k : IndexRange(nodes_num)) {
        const Span<Bounds<float3>> node_tiles = nodes[r_tiles.node_indices[k]].tile_bounds_;
        if (!node_tiles.is_empty()) {
          const float3 size = node_tiles[0].max - node_tiles[0].min;
          pad = std::max({size.x, size.y, size.z});
          break;
        }
      }
      const float reach = reach_radius + pad;
      bke::sharit_damage::add(
          object, Bounds<float3>{reach_center - float3(reach), reach_center + float3(reach)});
    }
    return r_tiles.queued;
  }
  Array<Vector<uint32_t>> node_tasks(nodes_num);
  r_tiles.node_moved.reinitialize(nodes_num);
  r_tiles.node_edge_verts.reinitialize(with_edge_verts ? nodes_num : 0);
  std::atomic<bool> missing_bounds = false;
  std::atomic<bool> reaches_hidden = false;
  const BitGroupVector<> &grid_hidden = subdiv_ccg.grid_hidden;
  const float3 center = reach_center;
  const float radius_sq = reach_radius * reach_radius * (1.0f + 1e-5f) + 1e-12f;
  const int tiles_per_grid = tiles * tiles;
  threading::parallel_for(IndexRange(nodes_num), 1, [&](const IndexRange range) {
    for (const int k : range) {
      bke::pbvh::GridsNode &node = nodes[r_tiles.node_indices[k]];
      const Span<int> grids = node.grids();
      /* The current tile bounds are needed in any case: #grids_dab_finish updates them. */
      bke::pbvh::ensure_grid_tile_bounds(key.grid_area, subdiv_ccg.positions, node);
      const Span<Bounds<float3>> tile_bounds = orig_bounds.is_empty() ? node.tile_bounds_.as_span() :
                                                                        orig_bounds[k];
      if (tile_bounds.size() != int64_t(grids.size()) * tiles_per_grid ||
          node.tile_bounds_.size() != tile_bounds.size())
      {
        missing_bounds = true;
        continue;
      }
      BitVector<> moved(grids.size() * tiles_per_grid, false);
      Vector<uint32_t> &tasks = node_tasks[k];
      /* A node wholly inside the sphere (its bounds' farthest corner within it; the node bounds are
       * the union of its tile bounds, #set_grid_tile_bounds) takes every tile untested. Only a
       * superset could come of stale bounds: the kernels test each vertex. */
      bool all_inside = false;
      if (orig_bounds.is_empty()) {
        const Bounds<float3> &nb = node.bounds();
        const float3 far = math::max(math::abs(center - nb.min), math::abs(nb.max - center));
        all_inside = math::length_squared(far) <= radius_sq;
      }
      if (all_inside) {
        tasks.reserve(grids.size() * tiles_per_grid * 2);
      }
      for (const int i : grids.index_range()) {
        const bool grid_has_hidden = !grid_hidden.is_empty() &&
                                     bits::any_bit_set(grid_hidden[grids[i]]);
        for (const int ty : IndexRange(tiles)) {
          for (const int tx : IndexRange(tiles)) {
            if (!all_inside) {
              const Bounds<float3> &bounds = tile_bounds[i * tiles_per_grid + ty * tiles + tx];
              const float3 nearest = math::clamp(center, bounds.min, bounds.max);
              if (math::distance_squared(nearest, center) > radius_sq) {
                continue;
              }
            }
            if (grid_has_hidden) {
              reaches_hidden = true;
            }
            tasks.append(uint32_t(orig_bounds.is_empty() ? grids[i] : i));
            tasks.append(uint32_t(tx) | (uint32_t(ty) << 16));
            /* A vertex on a tile's first row or column is also in the tile before. */
            const int base = i * tiles_per_grid;
            moved[base + ty * tiles + tx].set();
            if (tx > 0) {
              moved[base + ty * tiles + tx - 1].set();
            }
            if (ty > 0) {
              moved[base + (ty - 1) * tiles + tx].set();
              if (tx > 0) {
                moved[base + (ty - 1) * tiles + tx - 1].set();
              }
            }
            if (with_edge_verts && (tx == 0 || ty == 0 || tx == tiles - 1 || ty == tiles - 1)) {
              const int x0 = tx * bke::pbvh::GRID_TILE, y0 = ty * bke::pbvh::GRID_TILE;
              const int x1 = tx == tiles - 1 ? grid_size : x0 + bke::pbvh::GRID_TILE;
              const int y1 = ty == tiles - 1 ? grid_size : y0 + bke::pbvh::GRID_TILE;
              Vector<int> &edge_verts = r_tiles.node_edge_verts[k];
              for (int y = y0; y < y1; y++) {
                for (int x = x0; x < x1; x++) {
                  if (x == 0 || y == 0 || x == grid_size - 1 || y == grid_size - 1) {
                    edge_verts.append(i * key.grid_area + y * grid_size + x);
                  }
                }
              }
            }
          }
        }
      }
      r_tiles.node_moved[k] = std::move(moved);
    }
  });
  if (missing_bounds) {
    return declined("missing tile bounds");
  }
  if (reaches_hidden) {
    return declined("hidden vertices");
  }
  r_tiles.tasks.clear();
  r_tiles.node_first.reinitialize(nodes_num + 1);
  r_tiles.node_first[0] = 0;
  for (const int k : IndexRange(nodes_num)) {
    r_tiles.tasks.extend(node_tasks[k]);
    r_tiles.node_first[k + 1] = r_tiles.tasks.size() / 2;
  }
  if (r_tiles.tasks.size() / 2 < GPU_MIN_TILES) {
    return declined("few tiles", int64_t(r_tiles.tasks.size() / 2));
  }
  return true;
}

bool grids_queue_wanted(const Object &object, const Brush &brush)
{
  const SculptSession *ss = object.runtime->sculpt_session;
  if (ss == nullptr || ss->cache == nullptr || ss->subdiv_ccg == nullptr) {
    return false;
  }
  const StrokeCache &cache = *ss->cache;
  /* Accumulate off: the stroke's raycast, node search and area sample read the original
   * positions (what the queue writes is never read before it drains). */
  if (cache.accum ||
      !ELEM(brush.sculpt_brush_type, SCULPT_BRUSH_TYPE_DRAW, SCULPT_BRUSH_TYPE_INFLATE))
  {
    return false;
  }
  /* What reads the positions or the sculpt normal on the CPU within the dab: auto-masking's
   * factors, auto-smooth, the area-plane texture mapping (the brush's local matrix), cube tips,
   * vector displacement, cloth. */
  if (cache.automasking || brush.autosmooth_factor > 0.0f ||
      BKE_brush_has_cube_tip(&brush, PaintMode::Sculpt) ||
      brush.deform_target == BRUSH_DEFORM_TARGET_CLOTH_SIM ||
      brush_uses_vector_displacement(brush))
  {
    return false;
  }
  /* Textures: the 3D, view-plane and tiled mappings. The area-plane mapping reads the brush's local
   * matrix (made from the sculpt normal); random and stencil take the unqueued path. (View plane and
   * tiled were unqueued until 2026-11-22: their 11-17 mismatch, ~4e-2, is gone; queued they match
   * the CPU within 1.7e-6 for Draw and Inflate, raycast, mirror X. The dev switch
   * `gpu_queue_screen_tex_off_` keeps them unqueued, a control.) */
  if (const MTex *mtex = BKE_brush_mask_texture_get(&brush, PaintMode::Sculpt)) {
    if (mtex->tex && mtex->brush_map_mode != MTEX_MAP_MODE_3D) {
      if (!ELEM(mtex->brush_map_mode, MTEX_MAP_MODE_VIEW, MTEX_MAP_MODE_TILED) ||
          SHARIT_DEV_SWITCH("gpu_queue_screen_tex_off_"))
      {
        return false;
      }
    }
  }
  /* On by default; the dev switch `gpu_dab_queue_off_` turns it off (a control). */
  return !SHARIT_DEV_SWITCH("gpu_dab_queue_off_");
}

void grids_queue_drain(const bool positions_will_change)
{
  queue_drain(positions_will_change);
}

void grids_queue_drain_normal()
{
  if (dab_queue().pending && dab_queue().normal_result != nil) {
    queue_drain(false);
  }
}

void grids_queue_normal_superseded()
{
  dab_queue().normal_result = nil;
}

bool grids_queue_pending()
{
  return dab_queue().pending;
}

/** Matches `RayParams` in the kernel source. */
struct RayParams {
  float start[3];
  float start_depth;
  float inv_normal[3];
  float sx;
  float sy;
  float sz;
  int32_t kx;
  int32_t ky;
  int32_t kz;
  int32_t grid_size;
  int32_t grid_area;
  int32_t tiles;
  uint32_t tiles_per_grid;
  uint32_t tile_count;
};

bool grids_raycast(Object &object,
                   const float3 &ray_start,
                   const float3 &ray_normal,
                   const IsectRayPrecalc &isect_precalc,
                   float &r_depth)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.subdiv_ccg == nullptr || !SHARIT_DEV_SWITCH("gpu_raycast_") ||
      SHARIT_DEV_SWITCH("gpu_sculpt_off_"))
  {
    return false;
  }
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  if (!subdiv_ccg.grid_hidden.is_empty()) {
    return false; /* (Hidden faces: the CPU skips them.) */
  }
  queue_drain(false);
  bke::pbvh::Tree *pbvh = bke::object::pbvh_get(object);
  if (pbvh == nullptr || pbvh->type() != bke::pbvh::Type::Grids) {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int tiles = bke::pbvh::grid_tiles(key.grid_size);
  RayParams r{};
  for (int i = 0; i < 3; i++) {
    r.start[i] = ray_start[i];
    r.inv_normal[i] = 1.0f / ray_normal[i]; /* As #node_raycast_grids. */
  }
  r.start_depth = r_depth;
  r.sx = isect_precalc.sx;
  r.sy = isect_precalc.sy;
  r.sz = isect_precalc.sz;
  r.kx = isect_precalc.kx;
  r.ky = isect_precalc.ky;
  r.kz = isect_precalc.kz;
  r.grid_size = key.grid_size;
  r.grid_area = key.grid_area;
  r.tiles = tiles;
  r.tiles_per_grid = uint32_t(tiles * tiles);
  r.tile_count = uint32_t(int64_t(subdiv_ccg.grids_num) * tiles * tiles);
  uint32_t found = 0;
  {
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s) || s.raycast_pipeline == nil || s.ray_cull_pipeline == nil) {
        return false;
      }
      if (ss.cache == nullptr) {
        return false;
      }
      /* (The stroke noted first: the grid array's wrap is checked once a stroke.) */
      note_stroke(s, *ss.cache);
      if (!queue_stroke_ensure(s, object)) {
        return false;
      }
      /* Every node's tile bounds on the GPU: the queue's own, the others copied when changed. */
      {
        bke::sculpt_timing::Scope sync_timing(bke::sculpt_timing::GpuBounds);
        DabQueue &q = dab_queue();
        MutableSpan<bke::pbvh::GridsNode> nodes = pbvh->nodes<bke::pbvh::GridsNode>();
        for (const int n : nodes.index_range()) {
          if (!q.owned[n] && !node_bounds_sync(subdiv_ccg, n, nodes[n])) {
            return false;
          }
        }
      }
      size_t positions_offset = 0;
      id<MTLBuffer> positions = wrap(s,
                                     s.positions,
                                     subdiv_ccg.positions.data(),
                                     subdiv_ccg.positions.as_span().size_in_bytes(),
                                     positions_offset,
                                     true);
      const uint32_t init = as_uint_bits(r_depth);
      id<MTLBuffer> result = [s.device newBufferWithBytes:&init
                                                   length:sizeof(init)
                                                  options:MTLResourceStorageModeShared];
      const uint32_t args_init[3] = {0, 1, 1};
      id<MTLBuffer> args = [s.device newBufferWithBytes:args_init
                                                 length:sizeof(args_init)
                                                options:MTLResourceStorageModeShared];
      id<MTLBuffer> hits = [s.device newBufferWithLength:size_t(r.tile_count) * sizeof(uint32_t)
                                                 options:MTLResourceStorageModePrivate];
      if (positions == nil || result == nil || args == nil || hits == nil) {
        return false;
      }
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      [encoder setComputePipelineState:s.ray_cull_pipeline];
      [encoder setBytes:&r length:sizeof(r) atIndex:12];
      [encoder setBuffer:dab_queue().tile_bounds offset:0 atIndex:13];
      [encoder setBuffer:hits offset:0 atIndex:19];
      [encoder setBuffer:args offset:0 atIndex:20];
      [encoder dispatchThreads:MTLSizeMake(r.tile_count, 1, 1)
          threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
      [encoder setComputePipelineState:s.raycast_pipeline];
      [encoder setBuffer:positions offset:positions_offset atIndex:0];
      [encoder setBuffer:result offset:0 atIndex:15];
      [encoder dispatchThreadgroupsWithIndirectBuffer:args
                                 indirectBufferOffset:0
                                threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return false;
      }
      found = *static_cast<const uint32_t *>(result.contents);
    }
  }
  r_depth = from_uint_bits(found);
  bke::sculpt_timing::g_totals.gpu_rays++;
  return true;
}

bool grids_undo_check()
{
  return SHARIT_DEV_SWITCH("gpu_undo_check_");
}

/** #dab_tiles_select, queued when the caller and the dab can be (#grids_queue_wanted). A dab
 * the GPU declines runs on the CPU: the queue is drained for it first. */
static bool dab_tiles_impl(const Sculpt &sd,
                           Object &object,
                           const Brush &brush,
                           const IndexMask &node_mask,
                           const float3 &reach_center,
                           const float reach_radius,
                           const bool with_edge_verts,
                           const Span<Span<Bounds<float3>>> orig_bounds,
                           GridsDabTiles &r_tiles)
{
  r_tiles.queued = false;
  const bool queue = r_tiles.allow_queue && orig_bounds.is_empty() && !with_edge_verts &&
                     grids_queue_wanted(object, brush);
  const bool ok = dab_tiles_select(sd,
                                   object,
                                   brush,
                                   node_mask,
                                   reach_center,
                                   reach_radius,
                                   with_edge_verts,
                                   orig_bounds,
                                   queue,
                                   r_tiles);
  if (!ok || !r_tiles.queued) {
    queue_drain(true);
  }
  return ok;
}

bool grids_dab_tiles(const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const IndexMask &node_mask,
                     const float3 &reach_center,
                     const float reach_radius,
                     const bool with_edge_verts,
                     GridsDabTiles &r_tiles)
{
  return dab_tiles_impl(
      sd, object, brush, node_mask, reach_center, reach_radius, with_edge_verts, {}, r_tiles);
}

bool grids_smooth_inner(Object &object,
                        const Brush &brush,
                        const GridsDabTiles &tiles,
                        const float strength)
{
  return grids_smooth_iteration(
      object, brush, const_cast<GridsDabTiles &>(tiles), strength, {}, {}, false);
}

namespace {

/** The bounds pass after a dab: the moved tiles, node by node (#finish_prepare), their bounds on
 * the GPU (#finish_encode, in the brush's own command buffer when it can), then given to the nodes
 * (#finish_complete). */
struct FinishPass {
  Vector<uint32_t> tasks;
  Array<IndexRange> node_range;
  Array<Vector<int64_t>> node_tiles;
  id<MTLBuffer> task_buffer = nil;
  id<MTLBuffer> bounds_buffer = nil;
};

void finish_prepare(Object &object, const GridsDabTiles &tiles, FinishPass &pass)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int tile_side = bke::pbvh::grid_tiles(key.grid_size);
  const int tiles_per_grid = tile_side * tile_side;
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const int64_t nodes_num = tiles.node_indices.size();
  pass.node_range.reinitialize(nodes_num);
  pass.node_tiles.reinitialize(nodes_num);
  for (const int k : IndexRange(nodes_num)) {
    const Span<int> grids = nodes[tiles.node_indices[k]].grids();
    const int64_t first = pass.tasks.size() / 2;
    /* The dab's tiles and any others waiting for their bounds (put back by a restore, say):
     * #set_grid_tile_bounds takes the node's record. */
    BitVector<> moved = tiles.node_moved[k];
    if (std::optional<BitVector<>> pending = bke::pbvh::peek_grid_moved_tiles(grids,
                                                                               moved.size()))
    {
      for (const int64_t t : pending->index_range()) {
        if ((*pending)[t]) {
          moved[t].set();
        }
      }
    }
    for (const int64_t t : moved.index_range()) {
      if (moved[t]) {
        const int tile = int(t % tiles_per_grid);
        pass.tasks.append(uint32_t(grids[t / tiles_per_grid]));
        pass.tasks.append(uint32_t(tile % tile_side) | (uint32_t(tile / tile_side) << 16));
        pass.node_tiles[k].append(t);
      }
    }
    pass.node_range[k] = IndexRange::from_begin_end(first, pass.tasks.size() / 2);
  }
}

/** Called with the mutex held, the grid positions at 0 and the parameters (grid sizes) at 4: the
 * bounds pass into `encoder` (after the brush's dispatches, which a serial encoder finishes
 * first). False when Metal refused the buffers (nothing encoded). */
bool finish_encode(Shared &s, id<MTLComputeCommandEncoder> encoder, FinishPass &pass)
{
  if (pass.tasks.is_empty()) {
    return true;
  }
  pass.task_buffer = [s.device newBufferWithBytes:pass.tasks.data()
                                           length:pass.tasks.size() * sizeof(uint32_t)
                                          options:MTLResourceStorageModeShared];
  pass.bounds_buffer = [s.device newBufferWithLength:pass.tasks.size() / 2 * 6 * sizeof(float)
                                             options:MTLResourceStorageModeShared];
  if (pass.task_buffer == nil || pass.bounds_buffer == nil) {
    pass.task_buffer = pass.bounds_buffer = nil;
    return false;
  }
  [encoder setComputePipelineState:s.bounds_pipeline];
  [encoder setBuffer:pass.task_buffer offset:0 atIndex:3];
  [encoder setBuffer:pass.bounds_buffer offset:0 atIndex:6];
  [encoder dispatchThreadgroups:MTLSizeMake(pass.tasks.size() / 2, 1, 1)
          threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
  return true;
}

/** After the GPU work: the moved tiles recorded and the node bounds made, from the GPU's bounds
 * when `gpu_ok` and they were encoded, otherwise on the CPU. */
void finish_complete(Object &object, GridsDabTiles &tiles, const FinishPass &pass, const bool gpu_ok)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int tile_side = bke::pbvh::grid_tiles(key.grid_size);
  const int tiles_per_grid = tile_side * tile_side;
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  MutableSpan<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const int64_t nodes_num = tiles.node_indices.size();
  const bool gpu_bounds = gpu_ok && pass.bounds_buffer != nil;
  const Span<float> tile_bounds = gpu_bounds ?
                                      Span<float>(static_cast<const float *>(
                                                      pass.bounds_buffer.contents),
                                                  pass.tasks.size() / 2 * 6) :
                                      Span<float>();
  bke::sculpt_timing::Scope bounds_timing(bke::sculpt_timing::GpuBounds);
  bke::sharit_damage::Scope damage_scope(object);
  if (bke::pbvh::sculpt_debug_verify()) {
    /* (Development: what this dab hands to the normals, `sculpt_verify_`.) */
    int64_t marked = 0;
    std::string nodes_text;
    for (const int64_t k : IndexRange(nodes_num)) {
      for (const int64_t t : tiles.node_moved[k].index_range()) {
        marked += tiles.node_moved[k][t] ? 1 : 0;
      }
      nodes_text += " " + std::to_string(tiles.node_indices[k]);
    }
    char line[512];
    snprintf(line,
             sizeof(line),
             "dab: nodes %lld, tiles marked %lld, nodes%s",
             (long long)nodes_num,
             (long long)marked,
             nodes_text.substr(0, 300).c_str());
    bke::pbvh::sculpt_debug_log(line);
  }
  threading::parallel_for(IndexRange(nodes_num), 1, [&](const IndexRange range) {
    for (const int k : range) {
      bke::pbvh::GridsNode &node = nodes[tiles.node_indices[k]];
      bke::pbvh::record_grid_moved_tiles(node.grids(), std::move(tiles.node_moved[k]));
      if (gpu_bounds && node.tile_bounds_.size() == int64_t(node.grids().size()) * tiles_per_grid)
      {
        bke::pbvh::set_grid_tile_bounds(
            node,
            pass.node_tiles[k],
            tile_bounds.slice(pass.node_range[k].start() * 6, pass.node_range[k].size() * 6));
      }
      else {
        bke::pbvh::update_node_bounds_grids(key.grid_area, subdiv_ccg.positions, node);
      }
    }
  });
  if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.gpu_dabs++;
  }
}

}  // namespace

void grids_dab_finish(Object &object, GridsDabTiles &tiles)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  FinishPass pass;
  finish_prepare(object, tiles, pass);
  bool gpu_ok = false;
  if (!pass.tasks.is_empty()) {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      Bound bound;
      if (shared_ensure(s) &&
          bind_grids(s, *ss.subdiv_ccg, *ss.cache, nullptr, float3(0.0f), 1.0f, bound))
      {
        id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
        set_bound(encoder, bound);
        const bool encoded = finish_encode(s, encoder, pass);
        [encoder endEncoding];
        commit_and_wait(command_buffer);
        gpu_ok = encoded && command_buffer.error == nil;
      }
    }
  }
  finish_complete(object, tiles, pass, gpu_ok);
}

namespace {

/** A brush pass over the dab's tiles: Draw's offset, or Clay Strips with its strip space. False
 * when Metal failed (nothing moved then). */
enum class Pass { Offset, ClayStrips, Plane, SnakeHook, Multiplane, EraseDisplacement, SmearDisplacement };

void set_mat(Params &params, const float4x4 &mat)
{
  for (int col = 0; col < 4; col++) {
    for (int row = 0; row < 3; row++) {
      params.mat[col * 3 + row] = mat[col][row];
    }
  }
}

/** A brush pass over the dab's tiles; `setup` fills the pass's own parameters. The bounds pass
 * and the dab's finishing (#grids_dab_finish) come with it, in the same command buffer. False when
 * Metal failed (nothing moved then). */
bool fill_automask(
    Shared &s, const Object &object, const GridsDabTiles &tiles, bool node_local, Bound &bound);

/** Development: FNV-1a over `size` bytes (the `gpu_grids_log_` lines). */
uint64_t dev_hash(const void *data, const size_t size)
{
  const uint8_t *b = static_cast<const uint8_t *>(data);
  uint64_t h = 1469598103934665603ull;
  for (size_t i = 0; i < size; i++) {
    h = (h ^ b[i]) * 1099511628211ull;
  }
  return h;
}

/** Development: the parameter block's parts for the `gpu_grids_log_` lines. */
std::string dev_params(const Params &p)
{
  char line[320];
  snprintf(line,
           sizeof(line),
           "pre=%016llx tex=%016llx off=%.9g,%.9g,%.9g vn=%.9g,%.9g,%.9g str=%.9g loc=%.9g,%.9g,%.9g "
           "r=%.9g gpu_off=%d",
           (unsigned long long)dev_hash(&p, offsetof(Params, tex)),
           (unsigned long long)dev_hash(&p.tex, sizeof(p.tex)),
           p.offset[0],
           p.offset[1],
           p.offset[2],
           p.view_normal[0],
           p.view_normal[1],
           p.view_normal[2],
           p.strength,
           p.location[0],
           p.location[1],
           p.location[2],
           p.radius,
           p.offset_from_gpu);
  return line;
}


/**
 * Called with the mutex held: the brush texture for the kernels (#texture_params), when the pass
 * applies one (`apply`; the brushes whose CPU path ignores the texture pass false). False: the
 * GPU can't sample it as the CPU does (the dab goes to the CPU).
 */
bool bind_texture(
    Shared &s, const Object &object, const Brush &brush, const bool apply, Bound &bound)
{
  bound.params.tex.enabled = 0;
  if (!apply) {
    return true;
  }
  const SculptSession &ss = *object.runtime->sculpt_session;
  TextureImage image;
  if (!texture_params(brush, ss, bound.params.tex, image)) {
    return declined("texture the GPU can't sample");
  }
  if (bound.params.tex.enabled == 0) {
    return true;
  }
  bound.texture = wrap(s, s.texture, image.data, image.size, bound.texture_offset);
  if (SHARIT_DEV_SWITCH("gpu_grids_log_")) {
    const TextureParams &t = bound.params.tex;
    char line[512];
    snprintf(line,
             sizeof(line),
             "tex queued=%d mode=%d mouse=%.4f,%.4f invr=%.6g rot=%.4f win=%.1f,%.1f proj0=%.6g "
             "radius=%.6g loc=%.5f,%.5f,%.5f data=%p proj=%016llx pixels=%016llx",
             dab_queue().pending ? 1 : 0,
             t.map_mode,
             t.tex_mouse[0],
             t.tex_mouse[1],
             t.invradius,
             t.rotation,
             t.win_half[0],
             t.win_half[1],
             t.projection[0],
             ss.cache->radius,
             ss.cache->location_symm[0],
             ss.cache->location_symm[1],
             ss.cache->location_symm[2],
             image.data,
             (unsigned long long)dev_hash(t.projection, sizeof(t.projection)),
             (unsigned long long)dev_hash(image.data, image.size));
    declined(line);
  }
  return bound.texture != nil;
}

/** #dispatch_brush for a queued dab (Pass::Offset): committed without waiting. */
bool dispatch_queued(Object &object,
                     const Brush &brush,
                     GridsDabTiles &tiles,
                     const float3 &offset,
                     const FunctionRef<void(Params &)> setup)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  bool queued = false;
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      Bound bound;
      if (shared_ensure(s) && bind_grids(s, *ss.subdiv_ccg, *ss.cache, &brush, offset, 1.0f, bound))
      {
        if (setup) {
          setup(bound.params);
        }
        if (bind_texture(s, object, brush, true, bound) && queue_prepare(s, object, tiles)) {
          id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
          id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
          set_bound(encoder, bound);
          queued = queue_encode(s, encoder, tiles, s.offset_pipeline);
          [encoder endEncoding];
          if (queued) {
            if (SHARIT_DEV_SWITCH("gpu_grids_log_")) {
              char line[480];
              snprintf(line,
                       sizeof(line),
                       "queued %s params=%016llx size=%zu grids=%lld",
                       dev_params(bound.params).c_str(),
                       (unsigned long long)dev_hash(&bound.params, sizeof(bound.params)),
                       sizeof(bound.params),
                       (long long)tiles.queue_grids.size());
              declined(line);
              /* The tiles the GPU's cull reached and marked moved, when it is done. */
              id<MTLBuffer> args = dab_queue().last_args;
              [command_buffer addCompletedHandler:^(id<MTLCommandBuffer> /*done*/) {
                const uint32_t *a = static_cast<const uint32_t *>(args.contents);
                char tiles_line[96];
                snprintf(tiles_line, sizeof(tiles_line), "queued done reached=%u moved=%u", a[0], a[3]);
                declined(tiles_line);
              }];
              if (bound.params.tex.enabled != 0) {
                /* The texture's pixels when the GPU is done with the dab. */
                const TextureImage image{reinterpret_cast<const uint8_t *>(bound.texture.contents) +
                                             bound.texture_offset,
                                         size_t(bound.params.tex.width) * bound.params.tex.height *
                                             (bound.params.tex.format == 0 ? 4 :
                                              bound.params.tex.format == 1 ? 16 :
                                              bound.params.tex.format == 2 ? 12 :
                                                                             4)};
                [command_buffer addCompletedHandler:^(id<MTLCommandBuffer> /*done*/) {
                  char done_line[96];
                  snprintf(done_line,
                           sizeof(done_line),
                           "queued done pixels=%016llx",
                           (unsigned long long)dev_hash(image.data, image.size));
                  declined(done_line);
                }];
              }
            }
            queue_commit(command_buffer);
            /* (The dev switch `gpu_queue_wait_`: each queued dab waited for, a control.) */
            if (SHARIT_DEV_SWITCH("gpu_queue_wait_")) {
              [command_buffer waitUntilCompleted];
            }
          }
        }
      }
    }
  }
  if (!queued) {
    /* The CPU path follows. */
    queue_drain(true);
    return declined("queue refused");
  }
  return true;
}

bool dispatch_brush(Object &object,
                    const Brush &brush,
                    GridsDabTiles &tiles,
                    const float3 &offset,
                    const Pass pass,
                    const FunctionRef<void(Params &)> setup,
                    /* SHARiT (brushes, 11-22): binds the pass's own buffers (with the mutex held);
                     * false: nothing dispatched, the CPU path follows. */
                    const FunctionRef<bool(Shared &, id<MTLComputeCommandEncoder>)> bind_extra =
                        nullptr)
{
  if (tiles.queued) {
    BLI_assert(pass == Pass::Offset);
    return dispatch_queued(object, brush, tiles, offset, setup);
  }
  SculptSession &ss = *object.runtime->sculpt_session;
  FinishPass finish;
  finish_prepare(object, tiles, finish);
  bool gpu_bounds = false;
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s)) {
        return declined("no Metal");
      }
      Bound bound;
      if (!bind_grids(s, *ss.subdiv_ccg, *ss.cache, &brush, offset, 1.0f, bound)) {
        return declined("grid arrays not wrapped");
      }
      if (setup) {
        setup(bound.params);
      }
      if (ss.cache->automasking && !fill_automask(s, object, tiles, false, bound)) {
        return false;
      }
      if (!bind_texture(s, object, brush, pass != Pass::Multiplane, bound)) {
        return false;
      }
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() * sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      set_bound(encoder, bound);
      if (SHARIT_DEV_SWITCH("gpu_grids_log_")) {
        char line[480];
        snprintf(line,
                 sizeof(line),
                 "unqueued %s params=%016llx size=%zu reached=%lld",
                 dev_params(bound.params).c_str(),
                 (unsigned long long)dev_hash(&bound.params, sizeof(bound.params)),
                 sizeof(bound.params),
                 (long long)(tiles.tasks.size() / 2));
        declined(line);
      }
      [encoder setComputePipelineState:pass == Pass::ClayStrips ? s.clay_strips_pipeline :
                                       pass == Pass::Plane      ? s.plane_pipeline :
                                       pass == Pass::SnakeHook  ? s.snake_hook_pipeline :
                                       pass == Pass::Multiplane ? s.multiplane_pipeline :
                                       pass == Pass::EraseDisplacement ?
                                                                  s.erase_displacement_pipeline :
                                       pass == Pass::SmearDisplacement ?
                                                                  s.smear_displacement_pipeline :
                                                                  s.offset_pipeline];
      [encoder setBuffer:task_buffer offset:0 atIndex:3];
      if (bind_extra && !bind_extra(s, encoder)) {
        [encoder endEncoding];
        return declined("pass buffers");
      }
      [encoder dispatchThreadgroups:MTLSizeMake(tiles.tasks.size() / 2, 1, 1)
              threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
      const bool bounds_encoded = finish_encode(s, encoder, finish);
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return declined("GPU error");
      }
      gpu_bounds = bounds_encoded;
    }
  }
  finish_complete(object, tiles, finish, gpu_bounds);
  return true;
}

/** Matches `AreaParams` in the kernel source. */
struct AreaParams {
  float location[3];
  float position_radius_sq;
  float view_normal[3];
  float normal_radius_sq;
  float position_radius_inv;
  float normal_radius_inv;
  int use_center;
  int use_normal;
  int grid_size;
  int grid_area;
  int tiles;
  int pad;
};

/** A Metal buffer around an array for one use (the original positions of a node, say), and the
 * array's offset in it; nil when Metal refuses. */
id<MTLBuffer> wrap_once(Shared &s, const void *data, const size_t size, size_t &r_offset)
{
  const uintptr_t page = vm_page_size;
  const uintptr_t start = uintptr_t(data) & ~(page - 1);
  const uintptr_t end = (uintptr_t(data) + size + page - 1) & ~(page - 1);
  r_offset = uintptr_t(data) - start;
  return [s.device newBufferWithBytesNoCopy:reinterpret_cast<void *>(start)
                                     length:end - start
                                    options:MTLResourceStorageModeShared
                                deallocator:nil];
}

/** The VM object behind the address (with its region's start), 0 when unknown: an array freed and
 * made again at the same address has a new one. */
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
  return (uint64_t(info.obj_id) << 32) ^ uint64_t(region);
}

/**
 * Called with the mutex held: #wrap_once, but kept for the stroke `stroke` (the stroke cache), as
 * long as the same memory stays behind the address. For arrays that live through a stroke: the
 * nodes' undo copies.
 */
id<MTLBuffer> wrap_for_stroke(
    Shared &s, const void *stroke, const void *data, const size_t size, size_t &r_offset)
{
  if (stroke == nullptr) {
    return wrap_once(s, data, size, r_offset);
  }
  if (s.wraps_stroke != stroke) {
    s.stroke_wraps.clear();
    s.wraps_stroke = stroke;
  }
  const uintptr_t page = vm_page_size;
  const uintptr_t start = uintptr_t(data) & ~(page - 1);
  const uintptr_t end = (uintptr_t(data) + size + page - 1) & ~(page - 1);
  r_offset = uintptr_t(data) - start;
  const uint64_t object_first = region_object(start);
  const uint64_t object_last = region_object(end - 1);
  if (const Shared::StrokeWrap *cached = s.stroke_wraps.lookup_ptr(start)) {
    if (cached->length == end - start && object_first != 0 &&
        cached->object_first == object_first && cached->object_last == object_last)
    {
      return cached->buffer;
    }
  }
  id<MTLBuffer> buffer = [s.device newBufferWithBytesNoCopy:reinterpret_cast<void *>(start)
                                                     length:end - start
                                                    options:MTLResourceStorageModeShared
                                                deallocator:nil];
  if (buffer != nil && object_first != 0) {
    s.stroke_wraps.add_overwrite(start, {end - start, object_first, object_last, buffer});
  }
  return buffer;
}

/** A new stroke (or its first step): the last stroke's wrapped undo copies go (new ones may sit
 * where they were). Called with the mutex held. */
void note_stroke(Shared &s, const StrokeCache &cache)
{
  if (s.wraps_stroke != &cache || stroke_is_first_brush_step(cache)) {
    s.stroke_wraps.clear();
    s.wraps_stroke = &cache;
    s.stroke_generation++;
    DabQueue &q = dab_queue();
    std::lock_guard lock(q.times_mutex);
    q.last_gpu_end = 0.0;
  }
}

/**
 * Called with the mutex held, when the stroke has auto-masking: its factors for the vertices of
 * the dab's tiles (#auto_mask::calc_grids_factors_sparse, on the CPU), by grid vertex, bound for the
 * kernels (buffer 10). `node_local`: a task's grid is its place in the node (the original-position
 * passes). False when they can't be made.
 */
bool fill_automask(Shared &s,
                   const Object &object,
                   const GridsDabTiles &tiles,
                   const bool node_local,
                   Bound &bound)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  const StrokeCache &cache = *ss.cache;
  if (!cache.automasking || cache.vc == nullptr || cache.vc->depsgraph == nullptr) {
    return false;
  }
  const Depsgraph &depsgraph = *cache.vc->depsgraph;
  const auto_mask::Cache &automasking = *cache.automasking;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size = key.grid_size;
  const int tile_side = bke::pbvh::grid_tiles(grid_size);
  if (s.automask_values.size() != subdiv_ccg.positions.size()) {
    s.automask_values.reinitialize(subdiv_ccg.positions.size());
  }
  MutableSpan<float> values = s.automask_values;
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  bke::sculpt_timing::Scope timing(bke::sculpt_timing::GpuSelect);
  threading::parallel_for(tiles.node_indices.index_range(), 1, [&](const IndexRange range) {
    Vector<int> node_verts;
    Vector<float> factors;
    for (const int64_t k : range) {
      const bke::pbvh::GridsNode &node = nodes[tiles.node_indices[k]];
      const Span<int> grids = node.grids();
      node_verts.clear();
      for (int64_t t = tiles.node_first[k]; t < tiles.node_first[k + 1]; t++) {
        const uint32_t slot = tiles.tasks[t * 2];
        const uint32_t tile = tiles.tasks[t * 2 + 1];
        const int i = node_local ? int(slot) : int(grids.first_index(int(slot)));
        const int tx = int(tile & 0xffffu), ty = int(tile >> 16);
        const int x0 = tx * bke::pbvh::GRID_TILE, y0 = ty * bke::pbvh::GRID_TILE;
        const int x1 = tx == tile_side - 1 ? grid_size : x0 + bke::pbvh::GRID_TILE;
        const int y1 = ty == tile_side - 1 ? grid_size : y0 + bke::pbvh::GRID_TILE;
        for (int y = y0; y < y1; y++) {
          for (int x = x0; x < x1; x++) {
            node_verts.append(i * key.grid_area + y * grid_size + x);
          }
        }
      }
      factors.clear();
      factors.append_n_times(1.0f, node_verts.size());
      auto_mask::calc_grids_factors_sparse(
          depsgraph, object, automasking, node, grids, node_verts, factors);
      for (const int64_t v : node_verts.index_range()) {
        const int node_vert = node_verts[v];
        values[grids[node_vert / key.grid_area] * key.grid_area + node_vert % key.grid_area] =
            factors[v];
      }
    }
  });
  bound.automask = wrap(
      s, s.automask, values.data(), values.size_in_bytes(), bound.automask_offset);
  if (bound.automask == nil) {
    return false;
  }
  bound.params.use_automask = 1;
  return true;
}

}  // namespace

bool grids_smooth_iteration(Object &object,
                            const Brush &brush,
                            GridsDabTiles &tiles,
                            const float strength,
                            const Span<int> edge_verts,
                            const Span<float3> edge_moves,
                            const bool finish)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  FinishPass finish_pass;
  if (finish) {
    finish_prepare(object, tiles, finish_pass);
  }
  bool gpu_bounds = false;
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s)) {
        return false;
      }
      Bound bound;
      if (!bind_grids(s, subdiv_ccg, *ss.cache, &brush, float3(0.0f), strength, bound)) {
        return false;
      }
      if (s.scratch == nil) {
        s.scratch = [s.device newBufferWithLength:SMOOTH_CHUNK_TILES * TILE_THREADS * 3 *
                                                  sizeof(float)
                                          options:MTLResourceStorageModePrivate];
        if (s.scratch == nil) {
          return false;
        }
      }
      const int64_t tile_count = tiles.tasks.size() / 2;
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() *
                                                               sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      id<MTLBuffer> verts_buffer = nil, moves_buffer = nil;
      if (!edge_verts.is_empty()) {
        verts_buffer = [s.device newBufferWithBytes:edge_verts.data()
                                             length:edge_verts.size_in_bytes()
                                            options:MTLResourceStorageModeShared];
        moves_buffer = [s.device newBufferWithBytes:edge_moves.data()
                                             length:edge_moves.size_in_bytes()
                                            options:MTLResourceStorageModeShared];
        if (verts_buffer == nil || moves_buffer == nil) {
          return false;
        }
      }
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      set_bound(encoder, bound);
      [encoder setBuffer:s.scratch offset:0 atIndex:6];
      /* Chunk by chunk (a serial encoder: each dispatch sees the last one's writes). */
      for (int64_t first = 0; first < tile_count; first += SMOOTH_CHUNK_TILES) {
        const int64_t count = std::min<int64_t>(SMOOTH_CHUNK_TILES, tile_count - first);
        [encoder setBuffer:task_buffer offset:first * 2 * sizeof(uint32_t) atIndex:3];
        [encoder setComputePipelineState:s.smooth_pipeline];
        [encoder dispatchThreadgroups:MTLSizeMake(count, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
        [encoder setComputePipelineState:s.apply_pipeline];
        [encoder dispatchThreadgroups:MTLSizeMake(count, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
      }
      /* The grid-edge band's moves (computed on the CPU from the positions before the iteration),
       * after the inner moves are applied. */
      if (verts_buffer != nil) {
        const uint32_t count = uint32_t(edge_verts.size());
        [encoder setComputePipelineState:s.add_moves_pipeline];
        [encoder setBuffer:verts_buffer offset:0 atIndex:6];
        [encoder setBuffer:moves_buffer offset:0 atIndex:7];
        [encoder setBytes:&count length:sizeof(count) atIndex:8];
        [encoder dispatchThreads:MTLSizeMake(count, 1, 1)
           threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
      }
      const bool bounds_encoded = finish && finish_encode(s, encoder, finish_pass);
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return false;
      }
      gpu_bounds = bounds_encoded;
    }
  }
  if (finish) {
    finish_complete(object, tiles, finish_pass, gpu_bounds);
  }
  return true;
}

/** The grid-edge vertices of Mask Filter Smooth (#grids_mask_smooth_step) and their neighbors, for
 * one subdivision and node order, kept between iterations and filters. */
struct MaskBand {
  const SubdivCCG *subdiv_ccg = nullptr;
  int grids_num = 0;
  int grid_size = 0;
  Vector<int> slot_grids;
  Vector<int> slot_outs;
  /** CPU copies of the lists, for #mask_band_still_valid. */
  Array<uint32_t> first;
  Array<uint32_t> nbrs;
  id<MTLBuffer> grids_buffer = nil;
  id<MTLBuffer> outs_buffer = nil;
  id<MTLBuffer> verts_buffer = nil;
  id<MTLBuffer> band_outs_buffer = nil;
  id<MTLBuffer> first_buffer = nil;
  id<MTLBuffer> nbrs_buffer = nil;
};

MaskBand &mask_band()
{
  static MaskBand band;
  return band;
}

/** A new subdivision can sit where the kept one was, with the same sizes: some of the kept
 * vertices' neighbors are found again and compared. */
bool mask_band_still_valid(const MaskBand &band,
                           const SubdivCCG &subdiv_ccg,
                           const int edge_num,
                           const int grid_size)
{
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int64_t band_num = int64_t(band.slot_grids.size()) * edge_num;
  const int64_t step = std::max<int64_t>(band_num / 256, 1);
  SubdivCCGNeighbors neighbors;
  for (int64_t k = 0; k < band_num; k += step) {
    const int slot = int(k / edge_num);
    /* The k-th edge vertex of its grid, in the order the lists were made (rows in order: all of
     * the first row, the two ends of each inner row, all of the last). */
    const int e = int(k % edge_num);
    int x, y;
    if (e < grid_size) {
      x = e;
      y = 0;
    }
    else if (e < grid_size + 2 * (grid_size - 2)) {
      const int e2 = e - grid_size;
      y = 1 + e2 / 2;
      x = (e2 % 2 == 0) ? 0 : grid_size - 1;
    }
    else {
      x = e - grid_size - 2 * (grid_size - 2);
      y = grid_size - 1;
    }
    SubdivCCGCoord coord{};
    coord.grid_index = band.slot_grids[slot];
    coord.x = x;
    coord.y = y;
    BKE_subdiv_ccg_neighbor_coords_get(subdiv_ccg, coord, false, neighbors);
    const uint32_t first = band.first[k], last = band.first[k + 1];
    if (int64_t(last - first) != neighbors.coords.size()) {
      return false;
    }
    for (const int64_t j : neighbors.coords.index_range()) {
      if (band.nbrs[first + j] != uint32_t(neighbors.coords[j].to_index(key))) {
        return false;
      }
    }
  }
  return true;
}

/** Makes `band` (if it isn't already) for these grids, in this order (#MaskBand). */
bool band_ensure(MaskBand &band,
                 const SubdivCCG &subdiv_ccg,
                 const Span<int> slot_grids,
                 const Span<int> slot_outs)
{
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;
  const int edge_num = 4 * (grid_size - 1);
  const int64_t band_num = int64_t(slot_grids.size()) * edge_num;
  /* The grid-edge vertices and their neighbors, as the CPU finds them: they depend only on the
   * grids' topology and the filter's node order, so they are kept for the next iteration and the
   * next filter (#MaskBand). */
  const bool band_valid = band.subdiv_ccg == &subdiv_ccg && band.grids_num == subdiv_ccg.grids_num &&
                          band.grid_size == grid_size && band.slot_grids.as_span() == slot_grids &&
                          band.slot_outs.as_span() == slot_outs && band.verts_buffer != nil &&
                          mask_band_still_valid(band, subdiv_ccg, edge_num, grid_size);
  if (!band_valid) {
    band = {};
    Array<uint32_t> band_verts(band_num);
    Array<uint32_t> band_outs(band_num);
    Array<uint32_t> counts(band_num);
    Array<Vector<uint32_t>> slot_nbrs(slot_grids.size());
    threading::parallel_for(slot_grids.index_range(), 1, [&](const IndexRange range) {
      SubdivCCGNeighbors neighbors;
      for (const int slot : range) {
        Vector<uint32_t> &nbrs = slot_nbrs[slot];
        nbrs.reserve(int64_t(edge_num) * 4);
        int64_t k = int64_t(slot) * edge_num;
        for (const int y : IndexRange(grid_size)) {
          for (const int x : IndexRange(grid_size)) {
            if (!(x == 0 || y == 0 || x == grid_size - 1 || y == grid_size - 1)) {
              continue;
            }
            const int offset = CCG_grid_xy_to_index(grid_size, x, y);
            SubdivCCGCoord coord{};
            coord.grid_index = slot_grids[slot];
            coord.x = x;
            coord.y = y;
            BKE_subdiv_ccg_neighbor_coords_get(subdiv_ccg, coord, false, neighbors);
            for (const SubdivCCGCoord neighbor : neighbors.coords) {
              nbrs.append(uint32_t(neighbor.to_index(key)));
            }
            counts[k] = uint32_t(neighbors.coords.size());
            band_verts[k] = uint32_t(slot_grids[slot] * grid_area + offset);
            band_outs[k] = uint32_t(slot_outs[slot] + offset);
            k++;
          }
        }
      }
    });
    /* Each slot's neighbors start where the earlier slots' end. */
    Array<int64_t> slot_start(slot_grids.size() + 1);
    slot_start[0] = 0;
    for (const int slot : slot_grids.index_range()) {
      slot_start[slot + 1] = slot_start[slot] + slot_nbrs[slot].size();
    }
    Array<uint32_t> band_first(band_num + 1);
    Array<uint32_t> band_nbrs(std::max<int64_t>(slot_start.last(), 1));
    threading::parallel_for(slot_grids.index_range(), 1, [&](const IndexRange range) {
      for (const int slot : range) {
        uint32_t total = uint32_t(slot_start[slot]);
        for (int64_t k = int64_t(slot) * edge_num; k < int64_t(slot + 1) * edge_num; k++) {
          band_first[k] = total;
          total += counts[k];
        }
        std::copy(slot_nbrs[slot].begin(),
                  slot_nbrs[slot].end(),
                  band_nbrs.begin() + slot_start[slot]);
      }
    });
    band_first[band_num] = uint32_t(slot_start.last());
    Shared &s0 = shared();
    std::lock_guard lock0(s0.mutex);
    if (!shared_ensure(s0)) {
      return false;
    }
    const auto upload = [&](const Span<uint32_t> data) {
      return [s0.device newBufferWithBytes:data.data()
                                    length:std::max<size_t>(data.size_in_bytes(), 4)
                                   options:MTLResourceStorageModeShared];
    };
    Array<uint32_t> grids_u32(slot_grids.size()), outs_u32(slot_grids.size());
    for (const int slot : slot_grids.index_range()) {
      grids_u32[slot] = uint32_t(slot_grids[slot]);
      outs_u32[slot] = uint32_t(slot_outs[slot]);
    }
    band.grids_buffer = upload(grids_u32);
    band.outs_buffer = upload(outs_u32);
    band.verts_buffer = upload(band_verts);
    band.band_outs_buffer = upload(band_outs);
    band.first_buffer = upload(band_first);
    band.nbrs_buffer = upload(band_nbrs);
    if (band.grids_buffer == nil || band.outs_buffer == nil || band.verts_buffer == nil ||
        band.band_outs_buffer == nil || band.first_buffer == nil || band.nbrs_buffer == nil)
    {
      band = {};
      return false;
    }
    band.subdiv_ccg = &subdiv_ccg;
    band.grids_num = subdiv_ccg.grids_num;
    band.grid_size = grid_size;
    band.slot_grids = slot_grids;
    band.slot_outs = slot_outs;
    band.first = std::move(band_first);
    band.nbrs = std::move(band_nbrs);
  }

  return true;
}

/** A multires filter step was made on the GPU (the checker's `gpu_filters`). */
static void note_filter_step()
{
  if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.gpu_filter_steps++;
  }
}

bool grids_mask_smooth_step(const SubdivCCG &subdiv_ccg,
                            const Span<int> slot_grids,
                            const Span<int> slot_outs,
                            const MutableSpan<float> new_masks)
{
  return grids_mask_filter_step(subdiv_ccg, slot_grids, slot_outs, new_masks, 0);
}

bool grids_mask_filter_step(const SubdivCCG &subdiv_ccg,
                            const Span<int> slot_grids,
                            const Span<int> slot_outs,
                            const MutableSpan<float> new_masks,
                            const int mode)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mask_filter_cpu_")) {
    return false;
  }
  const Span<float> masks = subdiv_ccg.masks;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  /* Hidden grid vertices keep their masks on the CPU (#copy_old_hidden_mask_grids): not here. */
  if (masks.is_empty() || !subdiv_ccg.grid_hidden.is_empty() || slot_grids.is_empty() ||
      key.grid_size < 3 || int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64)
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;
  const int edge_num = 4 * (grid_size - 1);

  const int64_t band_num = int64_t(slot_grids.size()) * edge_num;
  MaskBand &band = mask_band();
  if (!band_ensure(band, subdiv_ccg, slot_grids, slot_outs)) {
    return false;
  }

  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s)) {
      return false;
    }
    /* Smooth: its own kernels (F6c); Sharpen, Grow and Shrink: #grids_mask_filter's. */
    id<MTLComputePipelineState> inner_pipeline = mode == 0 ? s.mask_smooth_pipeline :
                                                             s.mask_filter_pipeline;
    id<MTLComputePipelineState> band_pipeline = mode == 0 ? s.mask_smooth_band_pipeline :
                                                            s.mask_filter_band_pipeline;
    if (inner_pipeline == nil || band_pipeline == nil) {
      return false;
    }
    size_t masks_offset = 0, out_offset = 0;
    id<MTLBuffer> masks_buffer = wrap(
        s, s.masks, masks.data(), masks.size_in_bytes(), masks_offset);
    id<MTLBuffer> out_buffer = wrap(
        s, s.mask_filter_out, new_masks.data(), new_masks.size_in_bytes(), out_offset);
    if (masks_buffer == nil || out_buffer == nil) {
      return false;
    }
    const uint32_t dims[4] = {
        uint32_t(grid_size), uint32_t(grid_area), uint32_t(slot_grids.size()), uint32_t(mode)};
    const uint32_t band_count = uint32_t(band_num);
    const uint32_t mode_u = uint32_t(mode);
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:0];
    [encoder setBuffer:out_buffer offset:out_offset atIndex:1];
    [encoder setComputePipelineState:inner_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBuffer:band.outs_buffer offset:0 atIndex:3];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder dispatchThreads:MTLSizeMake(size_t(slot_grids.size()) * size_t(grid_area), 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder setComputePipelineState:band_pipeline];
    [encoder setBuffer:band.verts_buffer offset:0 atIndex:2];
    [encoder setBuffer:band.band_outs_buffer offset:0 atIndex:3];
    [encoder setBuffer:band.first_buffer offset:0 atIndex:4];
    [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:5];
    [encoder setBytes:&band_count length:sizeof(band_count) atIndex:6];
    [encoder setBytes:&mode_u length:sizeof(mode_u) atIndex:7];
    [encoder dispatchThreads:MTLSizeMake(band_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  note_filter_step();
  return true;
}

MaskBand &filter_band()
{
  static MaskBand band;
  return band;
}

bool grids_filter_smooth_step(SubdivCCG &subdiv_ccg,
                              const Span<int> slot_grids,
                              const float strength)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mesh_filter_cpu_")) {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (!subdiv_ccg.grid_hidden.is_empty() || slot_grids.is_empty() || key.grid_size < 3 ||
      int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64)
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;
  const int edge_num = 4 * (grid_size - 1);
  const int64_t band_num = int64_t(slot_grids.size()) * edge_num;
  Vector<int> slot_outs(slot_grids.size());
  for (const int slot : slot_grids.index_range()) {
    slot_outs[slot] = slot * grid_area;
  }
  MaskBand &band = filter_band();
  if (!band_ensure(band, subdiv_ccg, slot_grids, slot_outs)) {
    return false;
  }
  const Span<float> masks = subdiv_ccg.masks;
  MutableSpan<float3> positions = subdiv_ccg.positions;

  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.filter_smooth_pipeline == nil ||
        s.filter_smooth_band_pipeline == nil || s.filter_apply_pipeline == nil)
    {
      return false;
    }
    const size_t scratch_size = size_t(slot_grids.size()) * size_t(grid_area) * 3 * sizeof(float);
    if (s.filter_scratch == nil || s.filter_scratch.length < scratch_size) {
      s.filter_scratch = nil;
      s.filter_scratch = [s.device newBufferWithLength:scratch_size
                                               options:MTLResourceStorageModePrivate];
    }
    size_t positions_offset = 0, masks_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(
        s, s.positions, positions.data(), positions.size_in_bytes(), positions_offset);
    id<MTLBuffer> masks_buffer = masks.is_empty() ?
                                     positions_buffer :
                                     wrap(s,
                                          s.masks,
                                          masks.data(),
                                          masks.size_in_bytes(),
                                          masks_offset);
    if (s.filter_scratch == nil || positions_buffer == nil || masks_buffer == nil) {
      return false;
    }
    const uint32_t dims[4] = {uint32_t(grid_size),
                              uint32_t(grid_area),
                              uint32_t(slot_grids.size()),
                              masks.is_empty() ? 0u : 1u};
    const uint32_t band_count = uint32_t(band_num);
    const float strength_mask[2] = {strength, masks.is_empty() ? 0.0f : 1.0f};
    const size_t verts_num = size_t(slot_grids.size()) * size_t(grid_area);
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:s.filter_scratch offset:0 atIndex:1];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:5];
    [encoder setComputePipelineState:s.filter_smooth_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder setBytes:&strength length:sizeof(strength) atIndex:6];
    [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder setComputePipelineState:s.filter_smooth_band_pipeline];
    [encoder setBuffer:band.verts_buffer offset:0 atIndex:2];
    [encoder setBuffer:band.band_outs_buffer offset:0 atIndex:3];
    [encoder setBuffer:band.first_buffer offset:0 atIndex:4];
    [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:5];
    [encoder setBytes:&band_count length:sizeof(band_count) atIndex:6];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:7];
    [encoder setBytes:strength_mask length:sizeof(strength_mask) atIndex:8];
    [encoder dispatchThreads:MTLSizeMake(band_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    /* All new positions are made from the old ones before any is written back. */
    [encoder memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [encoder setComputePipelineState:s.filter_apply_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  note_filter_step();
  return true;
}

bool grids_filter_sharpen_step(SubdivCCG &subdiv_ccg,
                               const Span<int> slot_grids,
                               const float strength,
                               const Span<float> sharpen_factors,
                               const Span<float3> detail_directions,
                               const float smooth_ratio,
                               const float intensify_detail_strength)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mesh_filter_cpu_")) {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (!subdiv_ccg.grid_hidden.is_empty() || slot_grids.is_empty() || key.grid_size < 3 ||
      int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64 ||
      sharpen_factors.size() != subdiv_ccg.positions.size() ||
      detail_directions.size() != subdiv_ccg.positions.size())
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;
  const int edge_num = 4 * (grid_size - 1);
  const int64_t band_num = int64_t(slot_grids.size()) * edge_num;
  Vector<int> slot_outs(slot_grids.size());
  for (const int slot : slot_grids.index_range()) {
    slot_outs[slot] = slot * grid_area;
  }
  /* The same lists as Mesh Filter Smooth's (same grids, same order). */
  MaskBand &band = filter_band();
  if (!band_ensure(band, subdiv_ccg, slot_grids, slot_outs)) {
    return false;
  }
  const Span<float> masks = subdiv_ccg.masks;
  MutableSpan<float3> positions = subdiv_ccg.positions;

  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.filter_sharpen_pipeline == nil ||
        s.filter_sharpen_band_pipeline == nil || s.filter_apply_pipeline == nil)
    {
      return false;
    }
    const size_t scratch_size = size_t(slot_grids.size()) * size_t(grid_area) * 3 * sizeof(float);
    if (s.filter_scratch == nil || s.filter_scratch.length < scratch_size) {
      s.filter_scratch = nil;
      s.filter_scratch = [s.device newBufferWithLength:scratch_size
                                               options:MTLResourceStorageModePrivate];
    }
    size_t positions_offset = 0, masks_offset = 0, sharpen_offset = 0, detail_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(
        s, s.positions, positions.data(), positions.size_in_bytes(), positions_offset);
    id<MTLBuffer> masks_buffer = masks.is_empty() ?
                                     positions_buffer :
                                     wrap(s,
                                          s.masks,
                                          masks.data(),
                                          masks.size_in_bytes(),
                                          masks_offset);
    id<MTLBuffer> sharpen_buffer = wrap_once(
        s, sharpen_factors.data(), sharpen_factors.size_in_bytes(), sharpen_offset);
    id<MTLBuffer> detail_buffer = wrap_once(
        s, detail_directions.data(), detail_directions.size_in_bytes(), detail_offset);
    if (s.filter_scratch == nil || positions_buffer == nil || masks_buffer == nil ||
        sharpen_buffer == nil || detail_buffer == nil)
    {
      return false;
    }
    const uint32_t dims[4] = {
        uint32_t(grid_size), uint32_t(grid_area), uint32_t(slot_grids.size()), 0u};
    const uint32_t band_count = uint32_t(band_num);
    const float params[4] = {
        strength, smooth_ratio, intensify_detail_strength, masks.is_empty() ? 0.0f : 1.0f};
    const size_t verts_num = size_t(slot_grids.size()) * size_t(grid_area);
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:s.filter_scratch offset:0 atIndex:1];
    [encoder setComputePipelineState:s.filter_sharpen_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:5];
    [encoder setBytes:params length:sizeof(params) atIndex:6];
    [encoder setBuffer:sharpen_buffer offset:sharpen_offset atIndex:7];
    [encoder setBuffer:detail_buffer offset:detail_offset atIndex:8];
    [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder setComputePipelineState:s.filter_sharpen_band_pipeline];
    [encoder setBuffer:band.verts_buffer offset:0 atIndex:2];
    [encoder setBuffer:band.band_outs_buffer offset:0 atIndex:3];
    [encoder setBuffer:band.first_buffer offset:0 atIndex:4];
    [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:5];
    [encoder setBytes:&band_count length:sizeof(band_count) atIndex:6];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:7];
    [encoder setBytes:params length:sizeof(params) atIndex:8];
    [encoder setBuffer:sharpen_buffer offset:sharpen_offset atIndex:9];
    [encoder setBuffer:detail_buffer offset:detail_offset atIndex:10];
    [encoder dispatchThreads:MTLSizeMake(band_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    /* All new positions are made from the old ones before any is written back. */
    [encoder memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [encoder setComputePipelineState:s.filter_apply_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  note_filter_step();
  return true;
}

bool grids_filter_surface_smooth_step(SubdivCCG &subdiv_ccg,
                                      const Span<int> slot_grids,
                                      const float strength,
                                      const float shape_preservation,
                                      const float current_vertex,
                                      const MutableSpan<float3> laplacian_disp,
                                      const bool first_step,
                                      const FunctionRef<void(MutableSpan<float3>)> gather_orig)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mesh_filter_cpu_")) {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (!subdiv_ccg.grid_hidden.is_empty() || slot_grids.is_empty() || key.grid_size < 3 ||
      int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64 ||
      laplacian_disp.size() != subdiv_ccg.positions.size())
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;
  const int edge_num = 4 * (grid_size - 1);
  const int64_t band_num = int64_t(slot_grids.size()) * edge_num;
  Vector<int> slot_outs(slot_grids.size());
  for (const int slot : slot_grids.index_range()) {
    slot_outs[slot] = slot * grid_area;
  }
  /* The same lists as Mesh Filter Smooth's (same grids, same order). */
  MaskBand &band = filter_band();
  if (!band_ensure(band, subdiv_ccg, slot_grids, slot_outs)) {
    return false;
  }
  const Span<float> masks = subdiv_ccg.masks;
  MutableSpan<float3> positions = subdiv_ccg.positions;
  const size_t verts_num = size_t(slot_grids.size()) * size_t(grid_area);

  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.filter_surface_first_pipeline == nil ||
        s.filter_surface_first_band_pipeline == nil || s.filter_surface_second_pipeline == nil ||
        s.filter_surface_second_band_pipeline == nil)
    {
      return false;
    }
    const size_t scratch_size = verts_num * 3 * sizeof(float);
    if (s.filter_scratch == nil || s.filter_scratch.length < scratch_size) {
      s.filter_scratch = nil;
      s.filter_scratch = [s.device newBufferWithLength:scratch_size
                                               options:MTLResourceStorageModePrivate];
    }
    /* The original positions don't change during the filter: gathered at its first step. */
    if (first_step || s.filter_orig == nil || s.filter_orig.length < scratch_size ||
        s.filter_orig_subdiv_ccg != &subdiv_ccg || s.filter_orig_grids.as_span() != slot_grids)
    {
      s.filter_orig_subdiv_ccg = nullptr;
      s.filter_orig_grids.clear();
      if (s.filter_orig == nil || s.filter_orig.length < scratch_size) {
        s.filter_orig = nil;
        s.filter_orig = [s.device newBufferWithLength:scratch_size
                                              options:MTLResourceStorageModeShared];
      }
      if (s.filter_orig == nil) {
        return false;
      }
      gather_orig(MutableSpan<float3>(static_cast<float3 *>(s.filter_orig.contents),
                                      int64_t(verts_num)));
      s.filter_orig_subdiv_ccg = &subdiv_ccg;
      s.filter_orig_grids = slot_grids;
    }
    size_t positions_offset = 0, masks_offset = 0, lap_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(
        s, s.positions, positions.data(), positions.size_in_bytes(), positions_offset);
    id<MTLBuffer> masks_buffer = masks.is_empty() ?
                                     positions_buffer :
                                     wrap(s,
                                          s.masks,
                                          masks.data(),
                                          masks.size_in_bytes(),
                                          masks_offset);
    id<MTLBuffer> lap_buffer = wrap_once(
        s, laplacian_disp.data(), laplacian_disp.size_in_bytes(), lap_offset);
    if (s.filter_scratch == nil || positions_buffer == nil || masks_buffer == nil ||
        lap_buffer == nil)
    {
      return false;
    }
    const uint32_t dims[4] = {
        uint32_t(grid_size), uint32_t(grid_area), uint32_t(slot_grids.size()), 0u};
    const uint32_t band_count = uint32_t(band_num);
    const float params[4] = {
        strength, shape_preservation, current_vertex, masks.is_empty() ? 0.0f : 1.0f};
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:s.filter_scratch offset:0 atIndex:1];
    /* First pass: inner vertices, then the grid edges. */
    [encoder setComputePipelineState:s.filter_surface_first_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:5];
    [encoder setBytes:params length:sizeof(params) atIndex:6];
    [encoder setBuffer:s.filter_orig offset:0 atIndex:7];
    [encoder setBuffer:lap_buffer offset:lap_offset atIndex:8];
    [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder setComputePipelineState:s.filter_surface_first_band_pipeline];
    [encoder setBuffer:band.verts_buffer offset:0 atIndex:2];
    [encoder setBuffer:band.band_outs_buffer offset:0 atIndex:3];
    [encoder setBuffer:band.first_buffer offset:0 atIndex:4];
    [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:5];
    [encoder setBytes:&band_count length:sizeof(band_count) atIndex:6];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:7];
    [encoder setBytes:params length:sizeof(params) atIndex:8];
    [encoder setBuffer:s.filter_orig offset:0 atIndex:9];
    [encoder setBuffer:lap_buffer offset:lap_offset atIndex:10];
    [encoder dispatchThreads:MTLSizeMake(band_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    /* Every laplacian and first-pass position is made before the second pass reads them. */
    [encoder memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [encoder setComputePipelineState:s.filter_surface_second_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:5];
    [encoder setBytes:params length:sizeof(params) atIndex:6];
    [encoder setBuffer:lap_buffer offset:lap_offset atIndex:8];
    [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder setComputePipelineState:s.filter_surface_second_band_pipeline];
    [encoder setBuffer:band.verts_buffer offset:0 atIndex:2];
    [encoder setBuffer:band.band_outs_buffer offset:0 atIndex:3];
    [encoder setBuffer:band.first_buffer offset:0 atIndex:4];
    [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:5];
    [encoder setBytes:&band_count length:sizeof(band_count) atIndex:6];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:7];
    [encoder setBytes:params length:sizeof(params) atIndex:8];
    [encoder setBuffer:lap_buffer offset:lap_offset atIndex:10];
    [encoder dispatchThreads:MTLSizeMake(band_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  note_filter_step();
  return true;
}

bool grids_detail_directions_step(const SubdivCCG &subdiv_ccg,
                                  const Span<int> slot_grids,
                                  const MutableSpan<float3> detail_directions)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mesh_filter_cpu_")) {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (slot_grids.is_empty() || key.grid_size < 3 ||
      int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64 ||
      detail_directions.size() != subdiv_ccg.positions.size())
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;
  const int edge_num = 4 * (grid_size - 1);
  const int64_t band_num = int64_t(slot_grids.size()) * edge_num;
  Vector<int> slot_outs(slot_grids.size());
  for (const int slot : slot_grids.index_range()) {
    slot_outs[slot] = slot * grid_area;
  }
  /* The same lists as the mesh filters' steps (same grids, same order). */
  MaskBand &band = filter_band();
  if (!band_ensure(band, subdiv_ccg, slot_grids, slot_outs)) {
    return false;
  }
  const Span<float3> positions = subdiv_ccg.positions;
  const size_t verts_num = size_t(slot_grids.size()) * size_t(grid_area);

  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.detail_directions_pipeline == nil ||
        s.detail_directions_band_pipeline == nil)
    {
      return false;
    }
    size_t positions_offset = 0, detail_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(
        s, s.positions, positions.data(), positions.size_in_bytes(), positions_offset);
    id<MTLBuffer> detail_buffer = wrap_once(
        s, detail_directions.data(), detail_directions.size_in_bytes(), detail_offset);
    if (positions_buffer == nil || detail_buffer == nil) {
      return false;
    }
    const uint32_t dims[4] = {
        uint32_t(grid_size), uint32_t(grid_area), uint32_t(slot_grids.size()), 0u};
    const uint32_t band_count = uint32_t(band_num);
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:detail_buffer offset:detail_offset atIndex:1];
    [encoder setComputePipelineState:s.detail_directions_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder setComputePipelineState:s.detail_directions_band_pipeline];
    [encoder setBuffer:band.verts_buffer offset:0 atIndex:2];
    [encoder setBuffer:band.first_buffer offset:0 atIndex:4];
    [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:5];
    [encoder setBytes:&band_count length:sizeof(band_count) atIndex:6];
    [encoder dispatchThreads:MTLSizeMake(band_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  return true;
}

bool grids_filter_relax_step(SubdivCCG &subdiv_ccg,
                             const Span<int> slot_grids,
                             const float strength)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mesh_filter_cpu_")) {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (!subdiv_ccg.grid_hidden.is_empty() || slot_grids.is_empty() || key.grid_size < 3 ||
      int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64 ||
      subdiv_ccg.normals.size() != subdiv_ccg.positions.size())
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;
  const int edge_num = 4 * (grid_size - 1);
  const int64_t band_num = int64_t(slot_grids.size()) * edge_num;
  Vector<int> slot_outs(slot_grids.size());
  for (const int slot : slot_grids.index_range()) {
    slot_outs[slot] = slot * grid_area;
  }
  /* The same lists as Mesh Filter Smooth's (same grids, same order). */
  MaskBand &band = filter_band();
  if (!band_ensure(band, subdiv_ccg, slot_grids, slot_outs)) {
    return false;
  }
  const Span<float> masks = subdiv_ccg.masks;
  MutableSpan<float3> positions = subdiv_ccg.positions;
  const Span<float3> normals = subdiv_ccg.normals;

  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.filter_relax_pipeline == nil ||
        s.filter_relax_band_pipeline == nil || s.filter_apply_pipeline == nil)
    {
      return false;
    }
    const size_t scratch_size = size_t(slot_grids.size()) * size_t(grid_area) * 3 * sizeof(float);
    if (s.filter_scratch == nil || s.filter_scratch.length < scratch_size) {
      s.filter_scratch = nil;
      s.filter_scratch = [s.device newBufferWithLength:scratch_size
                                               options:MTLResourceStorageModePrivate];
    }
    size_t positions_offset = 0, masks_offset = 0, normals_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(
        s, s.positions, positions.data(), positions.size_in_bytes(), positions_offset);
    id<MTLBuffer> masks_buffer = masks.is_empty() ?
                                     positions_buffer :
                                     wrap(s,
                                          s.masks,
                                          masks.data(),
                                          masks.size_in_bytes(),
                                          masks_offset);
    id<MTLBuffer> normals_buffer = wrap(
        s, s.normals, normals.data(), normals.size_in_bytes(), normals_offset);
    if (s.filter_scratch == nil || positions_buffer == nil || masks_buffer == nil ||
        normals_buffer == nil)
    {
      return false;
    }
    const uint32_t dims[4] = {
        uint32_t(grid_size), uint32_t(grid_area), uint32_t(slot_grids.size()), 0u};
    const uint32_t band_count = uint32_t(band_num);
    const float strength_mask[2] = {strength, masks.is_empty() ? 0.0f : 1.0f};
    const size_t verts_num = size_t(slot_grids.size()) * size_t(grid_area);
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:s.filter_scratch offset:0 atIndex:1];
    [encoder setComputePipelineState:s.filter_relax_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:5];
    [encoder setBytes:strength_mask length:sizeof(strength_mask) atIndex:6];
    [encoder setBuffer:normals_buffer offset:normals_offset atIndex:7];
    [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder setComputePipelineState:s.filter_relax_band_pipeline];
    [encoder setBuffer:band.verts_buffer offset:0 atIndex:2];
    [encoder setBuffer:band.band_outs_buffer offset:0 atIndex:3];
    [encoder setBuffer:band.first_buffer offset:0 atIndex:4];
    [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:5];
    [encoder setBytes:&band_count length:sizeof(band_count) atIndex:6];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:7];
    [encoder setBytes:strength_mask length:sizeof(strength_mask) atIndex:8];
    [encoder setBuffer:normals_buffer offset:normals_offset atIndex:9];
    [encoder dispatchThreads:MTLSizeMake(band_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    /* All new positions are made from the old ones before any is written back. */
    [encoder memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [encoder setComputePipelineState:s.filter_apply_pipeline];
    [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  note_filter_step();
  return true;
}

bool grids_mask_contrast_steps(const SubdivCCG &subdiv_ccg,
                               const Span<int> slot_grids,
                               const Span<int> slot_outs,
                               const MutableSpan<float> new_masks,
                               const float gain,
                               const float offset,
                               const int iterations)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mask_filter_cpu_")) {
    return false;
  }
  const Span<float> masks = subdiv_ccg.masks;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  /* Hidden grid vertices keep their masks on the CPU (#copy_old_hidden_mask_grids): not here. */
  if (masks.is_empty() || !subdiv_ccg.grid_hidden.is_empty() || slot_grids.is_empty() ||
      iterations < 1 || slot_grids.size() != slot_outs.size() ||
      int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64)
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  Array<uint32_t> grids_u32(slot_grids.size()), outs_u32(slot_grids.size());
  for (const int slot : slot_grids.index_range()) {
    grids_u32[slot] = uint32_t(slot_grids[slot]);
    outs_u32[slot] = uint32_t(slot_outs[slot]);
  }

  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.mask_contrast_pipeline == nil) {
      return false;
    }
    /* No neighbors are read, so no band lists: the slots alone. */
    id<MTLBuffer> grids_buffer = [s.device newBufferWithBytes:grids_u32.data()
                                                       length:grids_u32.as_span().size_in_bytes()
                                                      options:MTLResourceStorageModeShared];
    id<MTLBuffer> outs_buffer = [s.device newBufferWithBytes:outs_u32.data()
                                                      length:outs_u32.as_span().size_in_bytes()
                                                     options:MTLResourceStorageModeShared];
    size_t masks_offset = 0, out_offset = 0;
    id<MTLBuffer> masks_buffer = wrap(
        s, s.masks, masks.data(), masks.size_in_bytes(), masks_offset);
    id<MTLBuffer> out_buffer = wrap(
        s, s.mask_filter_out, new_masks.data(), new_masks.size_in_bytes(), out_offset);
    if (grids_buffer == nil || outs_buffer == nil || masks_buffer == nil || out_buffer == nil) {
      return false;
    }
    const uint32_t dims[4] = {uint32_t(key.grid_size),
                              uint32_t(key.grid_area),
                              uint32_t(slot_grids.size()),
                              uint32_t(iterations)};
    const float gain_offset[2] = {gain, offset};
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setComputePipelineState:s.mask_contrast_pipeline];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:0];
    [encoder setBuffer:out_buffer offset:out_offset atIndex:1];
    [encoder setBuffer:grids_buffer offset:0 atIndex:2];
    [encoder setBuffer:outs_buffer offset:0 atIndex:3];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder setBytes:gain_offset length:sizeof(gain_offset) atIndex:5];
    [encoder dispatchThreads:MTLSizeMake(size_t(slot_grids.size()) * size_t(key.grid_area), 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  note_filter_step();
  return true;
}

bool grids_filter_erase_displacement_step(SubdivCCG &subdiv_ccg,
                                          const Span<int> slot_grids,
                                          const float strength,
                                          const Span<float3> limit_positions)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mesh_filter_cpu_")) {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  MutableSpan<float3> positions = subdiv_ccg.positions;
  if (!subdiv_ccg.grid_hidden.is_empty() || slot_grids.is_empty() ||
      limit_positions.size() != positions.size() ||
      int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64)
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const Span<float> masks = subdiv_ccg.masks;
  Array<uint32_t> grids_u32(slot_grids.size());
  for (const int slot : slot_grids.index_range()) {
    grids_u32[slot] = uint32_t(slot_grids[slot]);
  }

  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.filter_erase_displacement_pipeline == nil) {
      return false;
    }
    id<MTLBuffer> grids_buffer = [s.device newBufferWithBytes:grids_u32.data()
                                                       length:grids_u32.as_span().size_in_bytes()
                                                      options:MTLResourceStorageModeShared];
    size_t positions_offset = 0, masks_offset = 0, limit_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(
        s, s.positions, positions.data(), positions.size_in_bytes(), positions_offset);
    id<MTLBuffer> masks_buffer = masks.is_empty() ?
                                     positions_buffer :
                                     wrap(s,
                                          s.masks,
                                          masks.data(),
                                          masks.size_in_bytes(),
                                          masks_offset);
    id<MTLBuffer> limit_buffer = wrap(s,
                                      s.filter_limit,
                                      limit_positions.data(),
                                      limit_positions.size_in_bytes(),
                                      limit_offset);
    if (grids_buffer == nil || positions_buffer == nil || masks_buffer == nil ||
        limit_buffer == nil)
    {
      return false;
    }
    const uint32_t dims[4] = {uint32_t(key.grid_size),
                              uint32_t(key.grid_area),
                              uint32_t(slot_grids.size()),
                              masks.is_empty() ? 0u : 1u};
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setComputePipelineState:s.filter_erase_displacement_pipeline];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:limit_buffer offset:limit_offset atIndex:1];
    [encoder setBuffer:grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:5];
    [encoder setBytes:&strength length:sizeof(strength) atIndex:6];
    [encoder dispatchThreads:MTLSizeMake(size_t(slot_grids.size()) * size_t(key.grid_area), 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  if (bke::pbvh::sculpt_debug_verify()) {
    bke::pbvh::sculpt_debug_log("gpu filter step: erase displacement");
  }
  note_filter_step();
  return true;
}

/** Relax Face Sets' flags for the filter band's vertices and their neighbors (whether each has one
 * face set around it), kept while the band's lists and the face sets (`key`) stay the same. */
struct FaceSetFlags {
  id<MTLBuffer> band_verts = nil;
  uint64_t key = 0;
  int64_t band_num = 0;
  id<MTLBuffer> unique_buffer = nil;
  id<MTLBuffer> nbr_unique_buffer = nil;
};

FaceSetFlags &face_set_flags()
{
  static FaceSetFlags flags;
  return flags;
}

bool grids_filter_relax_face_sets_step(
    SubdivCCG &subdiv_ccg,
    const Span<int> slot_grids,
    const float strength,
    const bool relax_face_sets,
    const uint64_t face_sets_key,
    const FunctionRef<bool(const SubdivCCGCoord &)> has_unique_face_set)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mesh_filter_cpu_")) {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (!subdiv_ccg.grid_hidden.is_empty() || slot_grids.is_empty() || key.grid_size < 3 ||
      int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64 ||
      subdiv_ccg.normals.size() != subdiv_ccg.positions.size())
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;
  const int edge_num = 4 * (grid_size - 1);
  const int64_t band_num = int64_t(slot_grids.size()) * edge_num;
  Vector<int> slot_outs(slot_grids.size());
  for (const int slot : slot_grids.index_range()) {
    slot_outs[slot] = slot * grid_area;
  }
  /* The same lists as Mesh Filter Smooth's and Relax's (same grids, same order). */
  MaskBand &band = filter_band();
  if (!band_ensure(band, subdiv_ccg, slot_grids, slot_outs)) {
    return false;
  }
  const Span<float> masks = subdiv_ccg.masks;
  MutableSpan<float3> positions = subdiv_ccg.positions;
  const Span<float3> normals = subdiv_ccg.normals;

  /* The flags: found on the CPU as the CPU path finds them, once for these lists and face sets
   * (a vertex inside a grid always has one face set, the base face's). */
  FaceSetFlags &flags = face_set_flags();
  if (flags.band_verts != band.verts_buffer || flags.key != face_sets_key ||
      flags.band_num != band_num || flags.unique_buffer == nil || flags.nbr_unique_buffer == nil)
  {
    flags = {};
    if (band.first.size() != band_num + 1 || band.verts_buffer.length < size_t(band_num) * 4) {
      return false;
    }
    const auto coord_of = [&](const uint32_t vert) {
      SubdivCCGCoord coord{};
      const int offset = int(vert % uint32_t(grid_area));
      coord.grid_index = int(vert / uint32_t(grid_area));
      coord.x = short(offset % grid_size);
      coord.y = short(offset / grid_size);
      return coord;
    };
    const auto on_edge = [&](const SubdivCCGCoord &coord) {
      return coord.x == 0 || coord.y == 0 || coord.x == grid_size - 1 || coord.y == grid_size - 1;
    };
    const Span<uint32_t> band_verts(static_cast<const uint32_t *>(band.verts_buffer.contents),
                                    band_num);
    const Span<uint32_t> band_first = band.first;
    const Span<uint32_t> band_nbrs = band.nbrs;
    const int64_t nbrs_num = band_first[band_num];
    Array<uint8_t> unique(std::max<int64_t>(band_num, 1));
    Array<uint8_t> nbr_unique(std::max<int64_t>(nbrs_num, 1));
    threading::parallel_for(IndexRange(band_num), 1024, [&](const IndexRange range) {
      for (const int64_t i : range) {
        unique[i] = has_unique_face_set(coord_of(band_verts[i])) ? 1 : 0;
        for (int64_t k = band_first[i]; k < band_first[i + 1]; k++) {
          const SubdivCCGCoord coord = coord_of(band_nbrs[k]);
          nbr_unique[k] = (!on_edge(coord) || has_unique_face_set(coord)) ? 1 : 0;
        }
      }
    });
    Shared &s0 = shared();
    std::lock_guard lock0(s0.mutex);
    if (!shared_ensure(s0)) {
      return false;
    }
    flags.unique_buffer = [s0.device newBufferWithBytes:unique.data()
                                                 length:size_t(unique.size())
                                                options:MTLResourceStorageModeShared];
    flags.nbr_unique_buffer = [s0.device newBufferWithBytes:nbr_unique.data()
                                                     length:size_t(nbr_unique.size())
                                                    options:MTLResourceStorageModeShared];
    if (flags.unique_buffer == nil || flags.nbr_unique_buffer == nil) {
      flags = {};
      return false;
    }
    flags.band_verts = band.verts_buffer;
    flags.key = face_sets_key;
    flags.band_num = band_num;
  }

  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.filter_relax_pipeline == nil ||
        s.filter_relax_fs_band_pipeline == nil || s.filter_apply_pipeline == nil ||
        s.filter_apply_band_pipeline == nil)
    {
      return false;
    }
    const size_t scratch_size = size_t(slot_grids.size()) * size_t(grid_area) * 3 * sizeof(float);
    if (s.filter_scratch == nil || s.filter_scratch.length < scratch_size) {
      s.filter_scratch = nil;
      s.filter_scratch = [s.device newBufferWithLength:scratch_size
                                               options:MTLResourceStorageModePrivate];
    }
    size_t positions_offset = 0, masks_offset = 0, normals_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(
        s, s.positions, positions.data(), positions.size_in_bytes(), positions_offset);
    id<MTLBuffer> masks_buffer = masks.is_empty() ?
                                     positions_buffer :
                                     wrap(s,
                                          s.masks,
                                          masks.data(),
                                          masks.size_in_bytes(),
                                          masks_offset);
    id<MTLBuffer> normals_buffer = wrap(
        s, s.normals, normals.data(), normals.size_in_bytes(), normals_offset);
    if (s.filter_scratch == nil || positions_buffer == nil || masks_buffer == nil ||
        normals_buffer == nil)
    {
      return false;
    }
    const uint32_t dims[4] = {
        uint32_t(grid_size), uint32_t(grid_area), uint32_t(slot_grids.size()), 0u};
    const uint32_t band_count = uint32_t(band_num);
    const uint32_t mode = relax_face_sets ? 1u : 0u;
    const float strength_mask[2] = {strength, masks.is_empty() ? 0.0f : 1.0f};
    const size_t verts_num = size_t(slot_grids.size()) * size_t(grid_area);
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:s.filter_scratch offset:0 atIndex:1];
    if (!relax_face_sets) {
      /* The whole-mesh step: the vertices inside the grids as Relax's (each has one face set). */
      [encoder setComputePipelineState:s.filter_relax_pipeline];
      [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
      [encoder setBytes:dims length:sizeof(dims) atIndex:4];
      [encoder setBuffer:masks_buffer offset:masks_offset atIndex:5];
      [encoder setBytes:strength_mask length:sizeof(strength_mask) atIndex:6];
      [encoder setBuffer:normals_buffer offset:normals_offset atIndex:7];
      [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
          threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    }
    [encoder setComputePipelineState:s.filter_relax_fs_band_pipeline];
    [encoder setBuffer:band.verts_buffer offset:0 atIndex:2];
    [encoder setBuffer:band.band_outs_buffer offset:0 atIndex:3];
    [encoder setBuffer:band.first_buffer offset:0 atIndex:4];
    [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:5];
    [encoder setBytes:&band_count length:sizeof(band_count) atIndex:6];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:7];
    [encoder setBytes:strength_mask length:sizeof(strength_mask) atIndex:8];
    [encoder setBuffer:normals_buffer offset:normals_offset atIndex:9];
    [encoder setBuffer:flags.unique_buffer offset:0 atIndex:10];
    [encoder setBuffer:flags.nbr_unique_buffer offset:0 atIndex:11];
    [encoder setBytes:&mode length:sizeof(mode) atIndex:12];
    [encoder dispatchThreads:MTLSizeMake(band_num, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    /* All new positions are made from the old ones before any is written back. */
    [encoder memoryBarrierWithScope:MTLBarrierScopeBuffers];
    if (relax_face_sets) {
      /* Only grid-edge vertices were made (no other moves in this step). */
      [encoder setComputePipelineState:s.filter_apply_band_pipeline];
      [encoder dispatchThreads:MTLSizeMake(band_num, 1, 1)
          threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    }
    else {
      [encoder setComputePipelineState:s.filter_apply_pipeline];
      [encoder setBuffer:band.grids_buffer offset:0 atIndex:2];
      [encoder setBytes:dims length:sizeof(dims) atIndex:4];
      [encoder dispatchThreads:MTLSizeMake(verts_num, 1, 1)
          threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    }
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  if (bke::pbvh::sculpt_debug_verify()) {
    bke::pbvh::sculpt_debug_log(relax_face_sets ? "gpu filter step: relax face sets (face sets)" :
                                                  "gpu filter step: relax face sets (whole)");
  }
  note_filter_step();
  return true;
}

bool grids_mask_smooth_verify()
{
  return bke::pbvh::sculpt_debug_verify();
}

void grids_mask_smooth_compare(const Span<float> gpu, const Span<float> cpu, const char *name)
{
  int64_t differ = 0;
  float max_diff = 0.0f;
  for (const int64_t i : gpu.index_range()) {
    const float d = std::abs(gpu[i] - cpu[i]);
    if (d != 0.0f || (std::isnan(gpu[i]) != std::isnan(cpu[i]))) {
      differ++;
      max_diff = std::max(max_diff, d);
    }
  }
  char line[160];
  snprintf(line,
           sizeof(line),
           "mask filter %s gpu vs cpu: %lld of %lld differ, max %.3g",
           name,
           (long long)differ,
           (long long)gpu.size(),
           double(max_diff));
  bke::pbvh::sculpt_debug_log(line);
}

bool grids_smooth_band_on_gpu()
{
  if (SHARIT_DEV_SWITCH("gpu_smooth_band_cpu_")) {
    return false;
  }
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  return shared_ensure(s) && s.smooth_band_pipeline != nil;
}

uint64_t grids_stroke_generation()
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  return s.stroke_generation;
}

bool grids_smooth_dab(Object &object,
                      const Brush &brush,
                      GridsDabTiles &tiles,
                      const Span<float> strengths,
                      const Span<int> band_verts,
                      const Span<uint32_t> band_first,
                      const Span<uint32_t> band_neighbors)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  if (strengths.is_empty() ||
      (!band_verts.is_empty() && band_first.size() != band_verts.size() + 1))
  {
    return false;
  }
  FinishPass finish_pass;
  finish_prepare(object, tiles, finish_pass);
  bool gpu_bounds = false;
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s) || s.smooth_band_pipeline == nil) {
        return false;
      }
      Bound bound;
      if (!bind_grids(s, subdiv_ccg, *ss.cache, &brush, float3(0.0f), strengths[0], bound)) {
        return false;
      }
      if (s.scratch == nil) {
        s.scratch = [s.device newBufferWithLength:SMOOTH_CHUNK_TILES * TILE_THREADS * 3 *
                                                  sizeof(float)
                                          options:MTLResourceStorageModePrivate];
        if (s.scratch == nil) {
          return false;
        }
      }
      const int64_t tile_count = tiles.tasks.size() / 2;
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() *
                                                               sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      const uint32_t band_count = uint32_t(band_verts.size());
      id<MTLBuffer> verts_buffer = nil, first_buffer = nil, neighbors_buffer = nil,
                    moves_buffer = nil;
      if (band_count != 0) {
        /* (A vertex of the band may have no neighbors at all: the list is never empty then.) */
        const uint32_t none = 0;
        verts_buffer = [s.device newBufferWithBytes:band_verts.data()
                                             length:band_verts.size_in_bytes()
                                            options:MTLResourceStorageModeShared];
        first_buffer = [s.device newBufferWithBytes:band_first.data()
                                             length:band_first.size_in_bytes()
                                            options:MTLResourceStorageModeShared];
        neighbors_buffer = band_neighbors.is_empty() ?
                               [s.device newBufferWithBytes:&none
                                                     length:sizeof(none)
                                                    options:MTLResourceStorageModeShared] :
                               [s.device newBufferWithBytes:band_neighbors.data()
                                                     length:band_neighbors.size_in_bytes()
                                                    options:MTLResourceStorageModeShared];
        moves_buffer = [s.device newBufferWithLength:size_t(band_count) * 3 * sizeof(float)
                                             options:MTLResourceStorageModePrivate];
        if (verts_buffer == nil || first_buffer == nil || neighbors_buffer == nil ||
            moves_buffer == nil)
        {
          return false;
        }
      }
      if (task_buffer == nil) {
        return false;
      }
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      set_bound(encoder, bound);
      /* A serial encoder: each dispatch sees the last one's writes. */
      for (const float strength : strengths) {
        bound.params.strength = strength;
        [encoder setBytes:&bound.params length:sizeof(bound.params) atIndex:4];
        /* The band's moves first: from the positions before the iteration. */
        if (band_count != 0) {
          [encoder setComputePipelineState:s.smooth_band_pipeline];
          [encoder setBuffer:verts_buffer offset:0 atIndex:6];
          [encoder setBuffer:moves_buffer offset:0 atIndex:7];
          [encoder setBytes:&band_count length:sizeof(band_count) atIndex:8];
          [encoder setBuffer:first_buffer offset:0 atIndex:9];
          [encoder setBuffer:neighbors_buffer offset:0 atIndex:17];
          [encoder dispatchThreads:MTLSizeMake(band_count, 1, 1)
             threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        }
        /* The inner vertices, chunk by chunk (they don't move the band, which they read). */
        [encoder setBuffer:s.scratch offset:0 atIndex:6];
        for (int64_t first = 0; first < tile_count; first += SMOOTH_CHUNK_TILES) {
          const int64_t count = std::min<int64_t>(SMOOTH_CHUNK_TILES, tile_count - first);
          [encoder setBuffer:task_buffer offset:first * 2 * sizeof(uint32_t) atIndex:3];
          [encoder setComputePipelineState:s.smooth_pipeline];
          [encoder dispatchThreadgroups:MTLSizeMake(count, 1, 1)
                  threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
          [encoder setComputePipelineState:s.apply_pipeline];
          [encoder dispatchThreadgroups:MTLSizeMake(count, 1, 1)
                  threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
        }
        /* The band's moves, applied. */
        if (band_count != 0) {
          [encoder setComputePipelineState:s.add_moves_pipeline];
          [encoder setBuffer:verts_buffer offset:0 atIndex:6];
          [encoder setBuffer:moves_buffer offset:0 atIndex:7];
          [encoder setBytes:&band_count length:sizeof(band_count) atIndex:8];
          [encoder dispatchThreads:MTLSizeMake(band_count, 1, 1)
             threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        }
      }
      const bool bounds_encoded = finish_encode(s, encoder, finish_pass);
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return false;
      }
      gpu_bounds = bounds_encoded;
    }
  }
  finish_complete(object, tiles, finish_pass, gpu_bounds);
  return true;
}

void grids_stroke_step(const Object &object)
{
  const SculptSession *ss = object.runtime->sculpt_session;
  if (ss == nullptr || ss->subdiv_ccg == nullptr || ss->cache == nullptr) {
    return;
  }
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  /* Every step of a stroke comes here, the first one too: a new stroke is noted before anything
   * can decline (the wraps are trusted for a stroke only after it was noted, #wrap). */
  note_stroke(s, *ss->cache);
}

bool grids_offset_brush(const Depsgraph & /*depsgraph*/,
                        const Sculpt &sd,
                        Object &object,
                        const Brush &brush,
                        const float3 &offset,
                        const IndexMask &node_mask)
{
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  tiles.allow_queue = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  if (!dispatch_brush(object, brush, tiles, offset, Pass::Offset, {})) {
    return false;
  }
  return true;
}

enum class OrigKernel { Grab, Layer, Slide, Elastic, Pose };

/** More of a pass measured at the original positions (Relax Slide's). */
struct OrigPassExtra {
  /** The tiles' vertices on grid edges (#GridsDabTiles::node_edge_verts) are wanted. */
  bool with_edge_verts = false;
  /** Every tile of the nodes, not those the brush's sphere reaches. */
  bool all_tiles = false;
  /** With the encoder, after #orig_pass's setup: the CPU's share, buffers. False: CPU path. */
  FunctionRef<bool(Shared &, Bound &, id<MTLComputeCommandEncoder>, const GridsDabTiles &)> before;
  /** Before node `k`'s dispatch. */
  FunctionRef<void(id<MTLComputeCommandEncoder>, const GridsDabTiles &, int64_t)> node;
  /** After the nodes' dispatches, in the same encoder. */
  FunctionRef<void(Shared &, id<MTLComputeCommandEncoder>)> after;
  /** After the GPU work, before the finishing step. */
  FunctionRef<void(const GridsDabTiles &)> done;
};

/**
 * A pass measured at the original positions (Grab, Draw Sharp, Layer): each node's undo copy
 * (positions at 6, normals at 1) and its grids (7) bound for its tiles. `setup` fills the pass's
 * own parameters and buffers (from 8). False: run the CPU path (nothing moved then).
 */
static bool orig_pass(const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float3 &offset,
                      const IndexMask &node_mask,
                      const OrigKernel kernel,
                      const FunctionRef<bool(Shared &, Bound &, id<MTLComputeCommandEncoder>)> setup,
                      const OrigPassExtra *extra = nullptr)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr || SHARIT_DEV_SWITCH("gpu_sculpt_off_")) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();

  /* Each node's original positions, normals and tile bounds. */
  Array<int> node_indices(node_mask.size());
  node_mask.to_indices(node_indices.as_mutable_span());
  const int64_t nodes_num = node_indices.size();
  Array<OrigPositionData> orig(nodes_num);
  Array<Span<Bounds<float3>>> orig_bounds(nodes_num);
  std::atomic<bool> usable = true;
  threading::parallel_for(IndexRange(nodes_num), 1, [&](const IndexRange range) {
    for (const int k : range) {
      const bke::pbvh::GridsNode &node = nodes[node_indices[k]];
      const std::optional<OrigPositionData> data = orig_position_data_lookup_grids(object, node);
      const int64_t size = int64_t(node.grids().size()) * key.grid_area;
      if (!data || data->positions.size() != size || data->normals.size() != size) {
        usable = false;
        continue;
      }
      orig[k] = *data;
      orig_bounds[k] = orig_tile_bounds_get(key, node, data->positions);
    }
  });
  if (!usable) {
    return declined("no original positions");
  }
  GridsDabTiles tiles;
  /* Relax Slide's grid-edge band (on the CPU) doesn't do auto-masking. */
  tiles.allow_automask = kernel != OrigKernel::Slide;
  tiles.allow_texture = kernel != OrigKernel::Slide;
  if (!dab_tiles_impl(sd,
                      object,
                      brush,
                      node_mask,
                      cache.location_symm,
                      (extra && extra->all_tiles) ? std::numeric_limits<float>::infinity() :
                                                    cache.radius,
                      extra && extra->with_edge_verts,
                      orig_bounds,
                      tiles))
  {
    return false;
  }

  /* The bounds pass goes into the same command buffer, unless the CPU still moves vertices after
   * the GPU (`done`). */
  const bool fold_bounds = !(extra && extra->done);
  FinishPass finish;
  if (fold_bounds) {
    finish_prepare(object, tiles, finish);
  }
  bool gpu_bounds = false;

  /* The nodes' grids, one after another, for the kernel to find the current positions. */
  Vector<int> all_grids;
  Array<int64_t> grids_first(nodes_num);
  for (const int k : IndexRange(nodes_num)) {
    grids_first[k] = all_grids.size();
    all_grids.extend(nodes[node_indices[k]].grids());
  }
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s)) {
        return false;
      }
      note_stroke(s, cache);
      Bound bound;
      if (!bind_grids(s, subdiv_ccg, cache, &brush, offset, 1.0f, bound)) {
        return false;
      }
      bound.params.front_face = (brush.flag & BRUSH_FRONTFACE) ? 1 : 0;
      if (cache.automasking && !fill_automask(s, object, tiles, true, bound)) {
        return false;
      }
      /* Elastic Deform's CPU path applies no texture. */
      if (!bind_texture(s,
                        object,
                        brush,
                        kernel == OrigKernel::Grab || kernel == OrigKernel::Layer,
                        bound))
      {
        return false;
      }
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() *
                                                               sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      id<MTLBuffer> grids_buffer = [s.device newBufferWithBytes:all_grids.data()
                                                         length:all_grids.size() * sizeof(int)
                                                        options:MTLResourceStorageModeShared];
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      if ((setup && !setup(s, bound, encoder)) ||
          (extra && extra->before && !extra->before(s, bound, encoder, tiles)))
      {
        [encoder endEncoding];
        return false;
      }
      set_bound(encoder, bound);
      [encoder setComputePipelineState:kernel == OrigKernel::Layer ? s.layer_pipeline :
                                       kernel == OrigKernel::Slide ? s.slide_pipeline :
                                       kernel == OrigKernel::Elastic ? s.elastic_pipeline :
                                       kernel == OrigKernel::Pose    ? s.pose_pipeline :
                                                                     s.grab_pipeline];
      bool wrapped = true;
      for (const int k : IndexRange(nodes_num)) {
        const int64_t count = tiles.node_first[k + 1] - tiles.node_first[k];
        if (count == 0) {
          continue;
        }
        size_t positions_offset = 0, normals_offset = 0;
        id<MTLBuffer> orig_positions = wrap_for_stroke(s,
                                                       &cache,
                                                       orig[k].positions.data(),
                                                       orig[k].positions.size_in_bytes(),
                                                       positions_offset);
        id<MTLBuffer> orig_normals = wrap_for_stroke(s,
                                                     &cache,
                                                     orig[k].normals.data(),
                                                     orig[k].normals.size_in_bytes(),
                                                     normals_offset);
        if (orig_positions == nil || orig_normals == nil) {
          wrapped = false;
          break;
        }
        [encoder setBuffer:orig_normals offset:normals_offset atIndex:1];
        [encoder setBuffer:orig_positions offset:positions_offset atIndex:6];
        [encoder setBuffer:grids_buffer offset:grids_first[k] * sizeof(int) atIndex:7];
        [encoder setBuffer:task_buffer
                    offset:tiles.node_first[k] * 2 * sizeof(uint32_t)
                   atIndex:3];
        if (extra && extra->node) {
          extra->node(encoder, tiles, k);
        }
        [encoder dispatchThreadgroups:MTLSizeMake(count, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
      }
      if (wrapped && extra && extra->after) {
        extra->after(s, encoder);
      }
      bool bounds_encoded = false;
      if (wrapped && fold_bounds) {
        bounds_encoded = finish_encode(s, encoder, finish);
      }
      [encoder endEncoding];
      if (!wrapped) {
        return false;
      }
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return false;
      }
      gpu_bounds = bounds_encoded;
    }
  }
  if (extra && extra->done) {
    extra->done(tiles);
  }
  if (fold_bounds) {
    finish_complete(object, tiles, finish, gpu_bounds);
  }
  else {
    grids_dab_finish(object, tiles);
  }
  return true;
}

/** A box in a brush's local space (`world_to_local`, as the brushes use it) within a sphere in
 * world space, as #sparse_grid_verts_in_local_box finds it. False when it isn't finite. */
static bool local_box_sphere(const float4x4 &world_to_local,
                             const float3 &local_min,
                             const float3 &local_max,
                             float3 &r_center,
                             float &r_radius)
{
  float4x4 affine = world_to_local;
  for (const int col : IndexRange(3)) {
    affine[col][3] = 0.0f;
  }
  affine[3][3] = 1.0f;
  const float4x4 local_to_world = math::invert(affine);
  r_center = math::transform_point(local_to_world, (local_min + local_max) * 0.5f);
  r_radius = 0.0f;
  for (const int corner : IndexRange(8)) {
    const float3 local(corner & 1 ? local_max.x : local_min.x,
                       corner & 2 ? local_max.y : local_min.y,
                       corner & 4 ? local_max.z : local_min.z);
    r_radius = std::max(r_radius,
                        math::distance(r_center, math::transform_point(local_to_world, local)));
  }
  return std::isfinite(r_radius + r_center.x + r_center.y + r_center.z);
}

/** Grab and Draw Sharp: the factor measured at the original positions (front faces from the
 * original normals). */
static bool orig_offset_brush(const Sculpt &sd,
                              Object &object,
                              const Brush &brush,
                              const float3 &offset,
                              const IndexMask &node_mask,
                              const bool silhouette)
{
  return orig_pass(
      sd,
      object,
      brush,
      offset,
      node_mask,
      OrigKernel::Grab,
      [&](Shared & /*s*/, Bound &bound, id<MTLComputeCommandEncoder> /*encoder*/) {
        if (silhouette) {
          const StrokeCache &cache = *object.runtime->sculpt_session->cache;
          const float sign = math::sign(
              math::dot(cache.initial_normal_symm, cache.grab_delta_symm));
          const float3 test_dir = math::normalize(offset) * sign;
          for (int i = 0; i < 3; i++) {
            bound.params.test_dir[i] = test_dir[i];
          }
          bound.params.silhouette = 1;
        }
        return true;
      });
}

bool grids_grab_brush(const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float3 &offset,
                      const IndexMask &node_mask)
{
  return orig_offset_brush(
      sd, object, brush, offset, node_mask, (brush.flag2 & BRUSH_GRAB_SILHOUETTE) != 0);
}

bool grids_elastic_deform_brush(const Sculpt &sd,
                                Object &object,
                                const Brush &brush,
                                const KelvinletParams &kelvinlet,
                                const float3 &grab_delta,
                                const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  OrigPassExtra extra;
  extra.all_tiles = true;
  return orig_pass(
      sd,
      object,
      brush,
      grab_delta,
      node_mask,
      OrigKernel::Elastic,
      [&](Shared & /*s*/, Bound &bound, id<MTLComputeCommandEncoder> /*encoder*/) {
        const float values[8] = {kelvinlet.a,
                                 kelvinlet.b,
                                 kelvinlet.c,
                                 kelvinlet.f,
                                 kelvinlet.radius_scaled[0],
                                 kelvinlet.radius_scaled[1],
                                 kelvinlet.radius_scaled[2],
                                 cache.bstrength * 20.0f};
        for (int i = 0; i < 8; i++) {
          bound.params.kelvinlet[i] = values[i];
        }
        bound.params.elastic_type = int(brush.elastic_deform_type);
        for (int i = 0; i < 3; i++) {
          bound.params.plane[i] = cache.sculpt_normal_symm[i];
        }
        return true;
      },
      &extra);
}

bool grids_mask_brush(const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float strength,
                      const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr || ss.subdiv_ccg->masks.is_empty() ||
      SHARIT_DEV_SWITCH("gpu_mask_brush_grids_off_"))
  {
    return false;
  }
  if ((brush.flag & BRUSH_FRONTFACE) && ss.subdiv_ccg->normals.is_empty()) {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s) || s.mask_brush_pipeline == nil) {
        return declined("no Metal");
      }
      Bound bound;
      if (!bind_grids(s, *ss.subdiv_ccg, *ss.cache, &brush, float3(0.0f), 1.0f, bound) ||
          bound.masks == nil)
      {
        return declined("grid arrays not wrapped");
      }
      /* The mask brush's factor doesn't include the mask (#fill_factor_from_hide). */
      bound.params.use_mask = 0;
      bound.params.strength = strength;
      if (ss.cache->automasking && !fill_automask(s, object, tiles, false, bound)) {
        return false;
      }
      if (!bind_texture(s, object, brush, true, bound)) {
        return false;
      }
      if (tiles.tasks.is_empty()) {
        return true;
      }
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() * sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      set_bound(encoder, bound);
      [encoder setComputePipelineState:s.mask_brush_pipeline];
      [encoder setBuffer:task_buffer offset:0 atIndex:3];
      [encoder dispatchThreadgroups:MTLSizeMake(tiles.tasks.size() / 2, 1, 1)
              threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return declined("GPU error");
      }
    }
  }
  if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.gpu_dabs++;
  }
  return true;
}

bool grids_face_set_brush(const Sculpt &sd,
                          Object &object,
                          const Brush &brush,
                          const float strength,
                          const int face_set_id,
                          MutableSpan<int> face_sets,
                          const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr || face_sets.is_empty() ||
      SHARIT_DEV_SWITCH("gpu_face_set_brush_grids_off_"))
  {
    return false;
  }
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  if ((brush.flag & BRUSH_FRONTFACE) && subdiv_ccg.normals.is_empty()) {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  /* (The unqueued task list names each tile by its grid's index: the kernel reads the grid's base
   * face from `grid_to_face`.) */
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s) || s.face_set_brush_pipeline == nil) {
        return declined("no Metal");
      }
      Bound bound;
      if (!bind_grids(s, *ss.subdiv_ccg, *ss.cache, &brush, float3(0.0f), 1.0f, bound)) {
        return declined("grid arrays not wrapped");
      }
      bound.params.strength = strength;
      bound.params.mode = face_set_id;
      if (ss.cache->automasking && !fill_automask(s, object, tiles, false, bound)) {
        return false;
      }
      if (!bind_texture(s, object, brush, true, bound)) {
        return false;
      }
      if (tiles.tasks.is_empty()) {
        return true;
      }
      size_t faces_offset = 0, face_sets_offset = 0;
      id<MTLBuffer> faces = wrap_once(s,
                                      subdiv_ccg.grid_to_face_map.data(),
                                      subdiv_ccg.grid_to_face_map.size_in_bytes(),
                                      faces_offset);
      id<MTLBuffer> sets = wrap_once(
          s, face_sets.data(), face_sets.size_in_bytes(), face_sets_offset);
      if (faces == nil || sets == nil) {
        return declined("face sets not wrapped");
      }
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() * sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      set_bound(encoder, bound);
      [encoder setComputePipelineState:s.face_set_brush_pipeline];
      [encoder setBuffer:task_buffer offset:0 atIndex:3];
      [encoder setBuffer:faces offset:faces_offset atIndex:8];
      [encoder setBuffer:sets offset:face_sets_offset atIndex:9];
      [encoder dispatchThreadgroups:MTLSizeMake(tiles.tasks.size() / 2, 1, 1)
              threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return declined("GPU error");
      }
    }
  }
  if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.gpu_dabs++;
  }
  return true;
}

/** The band of every grid (slot g = grid g): the grid-edge vertices' neighbors for the Smooth Mask
 * and Smear Multires Displacement brushes (made once for a subdivision, then checked). */
static MaskBand &all_grids_band()
{
  static MaskBand band;
  return band;
}

static bool all_grids_band_ensure(const SubdivCCG &subdiv_ccg)
{
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  Array<int> all_grids(subdiv_ccg.grids_num), all_outs(subdiv_ccg.grids_num);
  for (const int g : all_grids.index_range()) {
    all_grids[g] = g;
    all_outs[g] = g * key.grid_area;
  }
  return band_ensure(all_grids_band(), subdiv_ccg, all_grids, all_outs);
}

bool grids_smear_displacement_brush(const Sculpt &sd,
                                    Object &object,
                                    const Brush &brush,
                                    const float strength,
                                    const Span<float3> limit,
                                    const Span<float3> prev_displacement,
                                    const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr ||
      SHARIT_DEV_SWITCH("gpu_smear_displacement_grids_off_"))
  {
    return false;
  }
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (key.grid_size < 3 || limit.size() != subdiv_ccg.positions.size() ||
      prev_displacement.size() != subdiv_ccg.positions.size() ||
      !ELEM(brush.smear_deform_type,
            BRUSH_SMEAR_DEFORM_DRAG,
            BRUSH_SMEAR_DEFORM_PINCH,
            BRUSH_SMEAR_DEFORM_EXPAND))
  {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  if (!all_grids_band_ensure(subdiv_ccg)) {
    return declined("smear band");
  }
  const MaskBand &band = all_grids_band();
  const StrokeCache &cache = *ss.cache;
  /* As the CPU computes it for every vertex: the same subtraction. */
  const float3 drag = cache.location_symm - cache.last_location_symm;
  const int mode = brush.smear_deform_type == BRUSH_SMEAR_DEFORM_DRAG  ? 0 :
                   brush.smear_deform_type == BRUSH_SMEAR_DEFORM_PINCH ? 1 :
                                                                         2;
  return dispatch_brush(
      object,
      brush,
      tiles,
      drag,
      Pass::SmearDisplacement,
      [&](Params &params) {
        params.strength = strength;
        params.mode = mode;
        for (int i = 0; i < 3; i++) {
          params.offset[i] = drag[i];
          params.plane[i] = cache.location_symm[i];
        }
      },
      [&](Shared &s, id<MTLComputeCommandEncoder> encoder) {
        size_t limit_offset = 0, prev_offset = 0;
        id<MTLBuffer> limit_buffer = wrap_for_stroke(
            s, ss.cache, limit.data(), limit.size_in_bytes(), limit_offset);
        id<MTLBuffer> prev_buffer = wrap_for_stroke(s,
                                                    ss.cache,
                                                    prev_displacement.data(),
                                                    prev_displacement.size_in_bytes(),
                                                    prev_offset);
        if (limit_buffer == nil || prev_buffer == nil || s.smear_displacement_pipeline == nil) {
          return false;
        }
        [encoder setBuffer:limit_buffer offset:limit_offset atIndex:6];
        [encoder setBuffer:band.first_buffer offset:0 atIndex:7];
        [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:8];
        [encoder setBuffer:prev_buffer offset:prev_offset atIndex:9];
        return true;
      });
}

bool grids_filter_sphere_step(SubdivCCG &subdiv_ccg,
                              const Span<int> slot_grids,
                              const float strength)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mesh_filter_cpu_") ||
      SHARIT_DEV_SWITCH("gpu_filter_sphere_grids_off_"))
  {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  MutableSpan<float3> positions = subdiv_ccg.positions;
  if (!subdiv_ccg.grid_hidden.is_empty() || slot_grids.is_empty() ||
      int64_t(slot_grids.size()) * key.grid_area < GPU_MIN_TILES * 64)
  {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  const Span<float> masks = subdiv_ccg.masks;
  Array<uint32_t> grids_u32(slot_grids.size());
  for (const int slot : slot_grids.index_range()) {
    grids_u32[slot] = uint32_t(slot_grids[slot]);
  }
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.filter_sphere_pipeline == nil) {
      return false;
    }
    id<MTLBuffer> grids_buffer = [s.device newBufferWithBytes:grids_u32.data()
                                                       length:grids_u32.as_span().size_in_bytes()
                                                      options:MTLResourceStorageModeShared];
    size_t positions_offset = 0, masks_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(
        s, s.positions, positions.data(), positions.size_in_bytes(), positions_offset);
    id<MTLBuffer> masks_buffer = masks.is_empty() ?
                                     positions_buffer :
                                     wrap(s,
                                          s.masks,
                                          masks.data(),
                                          masks.size_in_bytes(),
                                          masks_offset);
    if (grids_buffer == nil || positions_buffer == nil || masks_buffer == nil) {
      return false;
    }
    const uint32_t dims[4] = {uint32_t(key.grid_size),
                              uint32_t(key.grid_area),
                              uint32_t(slot_grids.size()),
                              masks.is_empty() ? 0u : 1u};
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setComputePipelineState:s.filter_sphere_pipeline];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:grids_buffer offset:0 atIndex:2];
    [encoder setBytes:dims length:sizeof(dims) atIndex:4];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:5];
    [encoder setBytes:&strength length:sizeof(strength) atIndex:6];
    [encoder dispatchThreads:MTLSizeMake(size_t(slot_grids.size()) * size_t(key.grid_area), 1, 1)
        threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [encoder endEncoding];
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  note_filter_step();
  return true;
}

/** Relax Face Sets' per grid-edge vertex flags (#relax_vert_flags), every grid's, in band order,
 * kept while the subdivision, its grids and the caller's key (face sets, boundaries) stay. */
struct RelaxEdgeFlags {
  const SubdivCCG *subdiv_ccg = nullptr;
  int grids_num = 0;
  int grid_size = 0;
  uint64_t key = 0;
  id<MTLBuffer> buffer = nil;
  /** Whether every band vertex has at most 16 neighbors (the kernel's lists). */
  bool fits = false;
};

static RelaxEdgeFlags &relax_edge_flags()
{
  static RelaxEdgeFlags flags;
  return flags;
}

bool grids_relax_face_sets_brush(const Sculpt &sd,
                                 Object &object,
                                 const Brush &brush,
                                 const float strength,
                                 const bool relax_face_sets,
                                 const uint64_t flags_key,
                                 const FunctionRef<uint8_t(const SubdivCCGCoord &)> vert_flags,
                                 const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr || ss.subdiv_ccg->normals.is_empty() ||
      SHARIT_DEV_SWITCH("gpu_relax_fs_brush_grids_off_"))
  {
    return false;
  }
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (key.grid_size < 3) {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  if (!all_grids_band_ensure(subdiv_ccg)) {
    return declined("relax band");
  }
  const MaskBand &band = all_grids_band();
  const int edge_num = 4 * (key.grid_size - 1);
  RelaxEdgeFlags &flags = relax_edge_flags();
  if (flags.subdiv_ccg != &subdiv_ccg || flags.grids_num != subdiv_ccg.grids_num ||
      flags.grid_size != key.grid_size || flags.key != flags_key || flags.buffer == nil)
  {
    bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
    flags = {};
    Array<uint8_t> values(int64_t(subdiv_ccg.grids_num) * edge_num);
    threading::parallel_for(IndexRange(subdiv_ccg.grids_num), 16, [&](const IndexRange range) {
      for (const int grid : range) {
        int64_t k = int64_t(grid) * edge_num;
        for (const int y : IndexRange(key.grid_size)) {
          for (const int x : IndexRange(key.grid_size)) {
            if (!(x == 0 || y == 0 || x == key.grid_size - 1 || y == key.grid_size - 1)) {
              continue;
            }
            SubdivCCGCoord coord{};
            coord.grid_index = grid;
            coord.x = x;
            coord.y = y;
            values[k++] = vert_flags(coord);
          }
        }
      }
    });
    bool fits = true;
    for (const int64_t k : IndexRange(band.first.size() - 1)) {
      if (band.first[k + 1] - band.first[k] > 16) {
        fits = false;
        break;
      }
    }
    Shared &s0 = shared();
    std::lock_guard lock0(s0.mutex);
    if (!shared_ensure(s0)) {
      return false;
    }
    flags.buffer = [s0.device newBufferWithBytes:values.data()
                                          length:std::max<size_t>(values.size(), 4)
                                         options:MTLResourceStorageModeShared];
    if (flags.buffer == nil) {
      flags = {};
      return declined("relax flags");
    }
    flags.subdiv_ccg = &subdiv_ccg;
    flags.grids_num = subdiv_ccg.grids_num;
    flags.grid_size = key.grid_size;
    flags.key = flags_key;
    flags.fits = fits;
  }
  if (!flags.fits) {
    return declined("relax: a vertex with more than 16 neighbors");
  }
  const int64_t tasks_num = tiles.tasks.size() / 2;
  FinishPass finish;
  finish_prepare(object, tiles, finish);
  bool gpu_bounds = false;
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s) || s.relax_fs_brush_pipeline == nil ||
          s.ssmooth_apply_pipeline == nil)
      {
        return declined("no Metal");
      }
      Bound bound;
      if (!bind_grids(s, subdiv_ccg, *ss.cache, &brush, float3(0.0f), 1.0f, bound)) {
        return declined("grid arrays not wrapped");
      }
      bound.params.strength = strength;
      bound.params.mode = relax_face_sets ? 1 : 0;
      if (ss.cache->automasking && !fill_automask(s, object, tiles, false, bound)) {
        return false;
      }
      if (!bind_texture(s, object, brush, true, bound)) {
        return false;
      }
      if (tasks_num == 0) {
        return true;
      }
      /* The texture applies after the strength: the kernel's own, off in the factor's. */
      const TextureParams tex = bound.params.tex;
      bound.params.tex.enabled = 0;
      id<MTLBuffer> move_buffer = [s.device newBufferWithLength:size_t(tasks_num) * 81 * 12
                                                        options:MTLResourceStorageModePrivate];
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() * sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      if (move_buffer == nil || task_buffer == nil) {
        return declined("no memory");
      }
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      /* One serial encoder: every move made from the positions before any is applied. */
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      set_bound(encoder, bound);
      [encoder setBuffer:task_buffer offset:0 atIndex:3];
      [encoder setBuffer:flags.buffer offset:0 atIndex:6];
      [encoder setBuffer:band.first_buffer offset:0 atIndex:7];
      [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:8];
      [encoder setBytes:&tex length:sizeof(tex) atIndex:9];
      [encoder setBuffer:move_buffer offset:0 atIndex:12];
      const MTLSize groups = MTLSizeMake(size_t(tasks_num), 1, 1);
      const MTLSize threads = MTLSizeMake(9, 9, 1);
      [encoder setComputePipelineState:s.relax_fs_brush_pipeline];
      [encoder dispatchThreadgroups:groups threadsPerThreadgroup:threads];
      [encoder setComputePipelineState:s.ssmooth_apply_pipeline];
      [encoder dispatchThreadgroups:groups threadsPerThreadgroup:threads];
      const bool bounds_encoded = finish_encode(s, encoder, finish);
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return declined("GPU error");
      }
      gpu_bounds = bounds_encoded;
    }
  }
  /* (Counts the dab: #finish_complete.) */
  finish_complete(object, tiles, finish, gpu_bounds);
  return true;
}

bool grids_filter_orig_step(const Object &object,
                            const IndexMask &node_mask,
                            const int mode,
                            const float strength,
                            const int seed,
                            const void *filter_key)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_") || SHARIT_DEV_SWITCH("gpu_mesh_filter_cpu_") ||
      SHARIT_DEV_SWITCH("gpu_filter_orig_grids_off_"))
  {
    return false;
  }
  const SculptSession *ss = object.runtime->sculpt_session;
  if (ss == nullptr || ss->subdiv_ccg == nullptr || !ELEM(mode, 0, 1, 2)) {
    return false;
  }
  SubdivCCG &subdiv_ccg = *ss->subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (!subdiv_ccg.grid_hidden.is_empty() || node_mask.is_empty()) {
    return false;
  }
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  Array<int> node_indices(node_mask.size());
  node_mask.to_indices(node_indices.as_mutable_span());
  const int64_t nodes_num = node_indices.size();
  if (int64_t(subdiv_ccg.grids_num) * key.grid_area < GPU_MIN_TILES * 64) {
    return false;
  }
  bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
  /* Each node's undo copy: its original normals (Inflate, Random) or positions (Scale). */
  Array<Span<float3>> orig(nodes_num);
  Vector<int> all_grids;
  Array<int64_t> grids_first(nodes_num);
  for (const int64_t k : IndexRange(nodes_num)) {
    const bke::pbvh::GridsNode &node = nodes[node_indices[k]];
    const std::optional<OrigPositionData> data = orig_position_data_lookup_grids(object, node);
    const int64_t size = int64_t(node.grids().size()) * key.grid_area;
    if (!data || data->positions.size() != size || data->normals.size() != size) {
      return false;
    }
    orig[k] = mode == 1 ? data->positions : data->normals;
    grids_first[k] = all_grids.size();
    all_grids.extend(node.grids());
  }
  MutableSpan<float3> positions = subdiv_ccg.positions;
  const Span<float> masks = subdiv_ccg.masks;
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    if (!shared_ensure(s) || s.filter_orig_pipeline == nil) {
      return false;
    }
    size_t positions_offset = 0, masks_offset = 0;
    id<MTLBuffer> positions_buffer = wrap(
        s, s.positions, positions.data(), positions.size_in_bytes(), positions_offset);
    id<MTLBuffer> masks_buffer = masks.is_empty() ?
                                     positions_buffer :
                                     wrap(s,
                                          s.masks,
                                          masks.data(),
                                          masks.size_in_bytes(),
                                          masks_offset);
    id<MTLBuffer> grids_buffer = [s.device newBufferWithBytes:all_grids.data()
                                                       length:std::max<size_t>(
                                                                  all_grids.size() * sizeof(int), 4)
                                                      options:MTLResourceStorageModeShared];
    if (positions_buffer == nil || masks_buffer == nil || grids_buffer == nil) {
      return false;
    }
    const uint32_t seed_u = uint32_t(seed);
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setComputePipelineState:s.filter_orig_pipeline];
    [encoder setBuffer:positions_buffer offset:positions_offset atIndex:0];
    [encoder setBuffer:masks_buffer offset:masks_offset atIndex:5];
    [encoder setBytes:&strength length:sizeof(strength) atIndex:6];
    [encoder setBytes:&seed_u length:sizeof(seed_u) atIndex:7];
    bool wrapped = true;
    for (const int64_t k : IndexRange(nodes_num)) {
      const uint32_t count = uint32_t(orig[k].size());
      if (count == 0) {
        continue;
      }
      /* The undo copy as it is (no copy): kept wrapped for the filter (`filter_key`). */
      size_t orig_offset = 0;
      id<MTLBuffer> orig_buffer = wrap_for_stroke(
          s, filter_key, orig[k].data(), orig[k].size_in_bytes(), orig_offset);
      if (orig_buffer == nil) {
        wrapped = false;
        break;
      }
      const uint32_t dims[4] = {
          uint32_t(key.grid_area), count, uint32_t(mode), masks.is_empty() ? 0u : 1u};
      [encoder setBuffer:orig_buffer offset:orig_offset atIndex:1];
      [encoder setBuffer:grids_buffer offset:grids_first[k] * sizeof(int) atIndex:2];
      [encoder setBytes:dims length:sizeof(dims) atIndex:4];
      [encoder dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    }
    [encoder endEncoding];
    if (!wrapped) {
      return false;
    }
    {
      bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
      commit_and_wait(command_buffer);
    }
    if (command_buffer.error != nil) {
      return false;
    }
  }
  note_filter_step();
  return true;
}

bool grids_surface_smooth_brush(const Sculpt &sd,
                                Object &object,
                                const Brush &brush,
                                MutableSpan<float3> laplacian_disp,
                                const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr ||
      SHARIT_DEV_SWITCH("gpu_surface_smooth_grids_off_"))
  {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (key.grid_size < 3 || laplacian_disp.size() != subdiv_ccg.positions.size() ||
      brush.surface_smooth_iterations < 1 ||
      ((brush.flag & BRUSH_FRONTFACE) && subdiv_ccg.normals.is_empty()))
  {
    return false;
  }
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  /* Every tile of the nodes: the CPU makes every node vertex's Laplacian displacement, which the
   * displace step's neighbors read. */
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!dab_tiles_impl(sd,
                      object,
                      brush,
                      node_mask,
                      cache.location_symm,
                      std::numeric_limits<float>::infinity(),
                      false,
                      {},
                      tiles))
  {
    return false;
  }
  if (tiles.tasks.is_empty()) {
    return false;
  }
  if (!all_grids_band_ensure(subdiv_ccg)) {
    return declined("surface smooth band");
  }
  const MaskBand &band = all_grids_band();
  const int64_t tasks_num = tiles.tasks.size() / 2;
  const int64_t nodes_num = tiles.node_indices.size();

  FinishPass finish;
  finish_prepare(object, tiles, finish);
  bool gpu_bounds = false;
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s) || s.ssmooth_factor_pipeline == nil ||
          s.ssmooth_laplacian_pipeline == nil || s.ssmooth_apply_pipeline == nil ||
          s.ssmooth_displace_pipeline == nil)
      {
        return declined("no Metal");
      }
      /* Each tile's original positions (its node's undo copy), in its slots. */
      id<MTLBuffer> orig_buffer = [s.device newBufferWithLength:size_t(tasks_num) * 81 * 12
                                                        options:MTLResourceStorageModeShared];
      id<MTLBuffer> factor_buffer = [s.device newBufferWithLength:size_t(tasks_num) * 81 * 4
                                                          options:MTLResourceStorageModePrivate];
      id<MTLBuffer> move_buffer = [s.device newBufferWithLength:size_t(tasks_num) * 81 * 12
                                                        options:MTLResourceStorageModePrivate];
      if (orig_buffer == nil || factor_buffer == nil || move_buffer == nil) {
        return declined("no memory");
      }
      float3 *orig_slots = static_cast<float3 *>(orig_buffer.contents);
      const int grid_size = key.grid_size;
      const int tiles_side = bke::pbvh::grid_tiles(grid_size);
      std::atomic<bool> usable = true;
      threading::parallel_for(IndexRange(nodes_num), 1, [&](const IndexRange range) {
        for (const int k : range) {
          const bke::pbvh::GridsNode &node = nodes[tiles.node_indices[k]];
          const std::optional<OrigPositionData> data = orig_position_data_lookup_grids(object,
                                                                                         node);
          const Span<int> grids = node.grids();
          if (!data || data->positions.size() != int64_t(grids.size()) * key.grid_area) {
            usable = false;
            continue;
          }
          int last_grid = -1, local_grid = -1;
          for (int64_t t = tiles.node_first[k]; t < tiles.node_first[k + 1]; t++) {
            const int grid = int(tiles.tasks[t * 2]);
            if (grid != last_grid) {
              last_grid = grid;
              local_grid = int(std::find(grids.begin(), grids.end(), grid) - grids.begin());
              if (local_grid >= grids.size()) {
                usable = false;
                break;
              }
            }
            const uint32_t packed = tiles.tasks[t * 2 + 1];
            const int tx = int(packed & 0xffffu), ty = int(packed >> 16);
            const int x0 = tx * 8, y0 = ty * 8;
            const int x1 = tx == tiles_side - 1 ? grid_size : x0 + 8;
            const int y1 = ty == tiles_side - 1 ? grid_size : y0 + 8;
            for (int y = y0; y < y1; y++) {
              for (int x = x0; x < x1; x++) {
                orig_slots[t * 81 + (y - y0) * 9 + (x - x0)] =
                    data->positions[int64_t(local_grid) * key.grid_area + y * grid_size + x];
              }
            }
          }
        }
      });
      if (!usable) {
        return declined("no original positions");
      }
      Bound bound;
      if (!bind_grids(s, subdiv_ccg, cache, &brush, float3(0.0f), 1.0f, bound)) {
        return declined("grid arrays not wrapped");
      }
      bound.params.strength = cache.bstrength;
      bound.params.height = brush.surface_smooth_shape_preservation;
      bound.params.depth = brush.surface_smooth_current_vertex;
      if (cache.automasking && !fill_automask(s, object, tiles, false, bound)) {
        return false;
      }
      if (!bind_texture(s, object, brush, true, bound)) {
        return false;
      }
      size_t laplacian_offset = 0;
      id<MTLBuffer> laplacian_buffer = wrap_for_stroke(s,
                                                       ss.cache,
                                                       laplacian_disp.data(),
                                                       laplacian_disp.size_in_bytes(),
                                                       laplacian_offset);
      if (laplacian_buffer == nil) {
        return declined("laplacian not wrapped");
      }
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() * sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      /* One serial encoder: each pass reads what the ones before it wrote. */
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      set_bound(encoder, bound);
      [encoder setBuffer:task_buffer offset:0 atIndex:3];
      [encoder setBuffer:orig_buffer offset:0 atIndex:6];
      [encoder setBuffer:band.first_buffer offset:0 atIndex:7];
      [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:8];
      [encoder setBuffer:laplacian_buffer offset:laplacian_offset atIndex:9];
      [encoder setBuffer:factor_buffer offset:0 atIndex:11];
      [encoder setBuffer:move_buffer offset:0 atIndex:12];
      const MTLSize groups = MTLSizeMake(size_t(tasks_num), 1, 1);
      const MTLSize threads = MTLSizeMake(9, 9, 1);
      [encoder setComputePipelineState:s.ssmooth_factor_pipeline];
      [encoder dispatchThreadgroups:groups threadsPerThreadgroup:threads];
      for ([[maybe_unused]] const int iteration : IndexRange(brush.surface_smooth_iterations)) {
        [encoder setComputePipelineState:s.ssmooth_laplacian_pipeline];
        [encoder dispatchThreadgroups:groups threadsPerThreadgroup:threads];
        [encoder setComputePipelineState:s.ssmooth_apply_pipeline];
        [encoder dispatchThreadgroups:groups threadsPerThreadgroup:threads];
        [encoder setComputePipelineState:s.ssmooth_displace_pipeline];
        [encoder dispatchThreadgroups:groups threadsPerThreadgroup:threads];
      }
      const bool bounds_encoded = finish_encode(s, encoder, finish);
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return declined("GPU error");
      }
      gpu_bounds = bounds_encoded;
    }
  }
  /* (Counts the dab: #finish_complete.) */
  finish_complete(object, tiles, finish, gpu_bounds);
  return true;
}

bool grids_erase_displacement_brush(const Sculpt &sd,
                                    Object &object,
                                    const Brush &brush,
                                    const float strength,
                                    const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr ||
      SHARIT_DEV_SWITCH("gpu_erase_displacement_grids_off_"))
  {
    return false;
  }
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  /* The limit positions come from the cache only (it is off with `subdiv_nolimitcache_`). */
  const Span<float3> cached_limit = BKE_subdiv_ccg_limit_positions_begin(subdiv_ccg);
  if (cached_limit.size() != subdiv_ccg.positions.size()) {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  /* Every grid the dab reaches gets its limit positions (the same values the CPU's dab fills for
   * its moved vertices; a few more vertices here, kept for the next dabs). Grid by grid in
   * parallel (#BKE_subdiv_ccg_limit_positions_fill). */
  {
    bke::sculpt_timing::Scope select_timing(bke::sculpt_timing::GpuSelect);
    Vector<int> grids;
    int last = -1;
    for (int64_t i = 0; i < tiles.tasks.size(); i += 2) {
      const int grid = int(tiles.tasks[i]);
      if (grid != last) {
        grids.append(grid);
        last = grid;
      }
    }
    std::sort(grids.begin(), grids.end());
    grids.resize(std::unique(grids.begin(), grids.end()) - grids.begin());
    threading::parallel_for(grids.index_range(), 4, [&](const IndexRange range) {
      for (const int i : range) {
        BKE_subdiv_ccg_limit_positions_fill(subdiv_ccg, grids[i]);
      }
    });
  }
  return dispatch_brush(
      object,
      brush,
      tiles,
      float3(0.0f),
      Pass::EraseDisplacement,
      [&](Params &params) { params.strength = strength; },
      [&](Shared &s, id<MTLComputeCommandEncoder> encoder) {
        size_t limit_offset = 0;
        id<MTLBuffer> limit_buffer = wrap_for_stroke(s,
                                                     ss.cache,
                                                     cached_limit.data(),
                                                     cached_limit.size_in_bytes(),
                                                     limit_offset);
        if (limit_buffer == nil || s.erase_displacement_pipeline == nil) {
          return false;
        }
        [encoder setBuffer:limit_buffer offset:limit_offset atIndex:8];
        return true;
      });
}


bool grids_smooth_mask_brush(const Sculpt &sd,
                             Object &object,
                             const Brush &brush,
                             const Span<float> iteration_strengths,
                             const IndexMask &node_mask)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr || ss.subdiv_ccg->masks.is_empty() ||
      iteration_strengths.is_empty() || SHARIT_DEV_SWITCH("gpu_smooth_mask_grids_off_"))
  {
    return false;
  }
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (key.grid_size < 3 || ((brush.flag & BRUSH_FRONTFACE) && subdiv_ccg.normals.is_empty())) {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  /* The grid-edge vertices' neighbors, every grid's (made once for a subdivision, then checked). */
  if (!all_grids_band_ensure(subdiv_ccg)) {
    return declined("smooth mask band");
  }
  MaskBand &band = all_grids_band();
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s) || s.smooth_mask_brush_pipeline == nil ||
          s.smooth_mask_apply_pipeline == nil)
      {
        return declined("no Metal");
      }
      Bound bound;
      if (!bind_grids(s, subdiv_ccg, *ss.cache, &brush, float3(0.0f), 1.0f, bound) ||
          bound.masks == nil)
      {
        return declined("grid arrays not wrapped");
      }
      /* The factor doesn't include the mask (#fill_factor_from_hide). */
      bound.params.use_mask = 0;
      if (ss.cache->automasking && !fill_automask(s, object, tiles, false, bound)) {
        return false;
      }
      if (!bind_texture(s, object, brush, true, bound)) {
        return false;
      }
      if (tiles.tasks.is_empty()) {
        return true;
      }
      /* The texture applies after the strength: the kernel's own, off in the factor's. */
      const TextureParams tex = bound.params.tex;
      bound.params.tex.enabled = 0;
      const size_t out_size = subdiv_ccg.masks.as_span().size_in_bytes();
      if (s.smooth_mask_out == nil || s.smooth_mask_out.length < out_size) {
        s.smooth_mask_out = nil;
        s.smooth_mask_out = [s.device newBufferWithLength:out_size
                                                  options:MTLResourceStorageModePrivate];
        if (s.smooth_mask_out == nil) {
          return declined("no memory");
        }
      }
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() * sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      const size_t groups = tiles.tasks.size() / 2;
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      /* One serial encoder: each iteration's two passes in order, each reading what the one before
       * wrote. */
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      for (const float strength : iteration_strengths) {
        bound.params.strength = strength;
        set_bound(encoder, bound);
        [encoder setBuffer:task_buffer offset:0 atIndex:3];
        [encoder setBuffer:s.smooth_mask_out offset:0 atIndex:6];
        [encoder setBuffer:band.first_buffer offset:0 atIndex:7];
        [encoder setBuffer:band.nbrs_buffer offset:0 atIndex:8];
        [encoder setBytes:&tex length:sizeof(tex) atIndex:9];
        [encoder setComputePipelineState:s.smooth_mask_brush_pipeline];
        [encoder dispatchThreadgroups:MTLSizeMake(groups, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
        [encoder setComputePipelineState:s.smooth_mask_apply_pipeline];
        [encoder dispatchThreadgroups:MTLSizeMake(groups, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
      }
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return declined("GPU error");
      }
    }
  }
  if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.gpu_dabs++;
  }
  return true;
}

bool grids_pose_brush(const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const pose::IKChain &chain,
                      const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr ||
      brush.deform_target != BRUSH_DEFORM_TARGET_GEOMETRY ||
      SHARIT_DEV_SWITCH("gpu_pose_grids_off_"))
  {
    return false;
  }
  {
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    if (!shared_ensure(s) || s.pose_pipeline == nil) {
      return false;
    }
  }
  PoseGpuSegments segments;
  if (!pose_gpu_segments_fill(chain, segments)) {
    return declined("pose: segments");
  }
  const int64_t verts_num = ss.subdiv_ccg->positions.size();
  for (const pose::IKChainSegment &segment : chain.segments) {
    if (segment.weights.size() != verts_num) {
      return declined("pose: weights");
    }
  }
  const StrokeCache &cache = *ss.cache;
  OrigPassExtra extra;
  extra.all_tiles = true;
  return orig_pass(
      sd,
      object,
      brush,
      float3(0.0f),
      node_mask,
      OrigKernel::Pose,
      [&](Shared &s, Bound & /*bound*/, id<MTLComputeCommandEncoder> encoder) {
        [encoder setBytes:segments.matrices.data()
                   length:segments.matrices.size() * sizeof(float)
                  atIndex:8];
        [encoder setBytes:&segments.segments_num length:sizeof(int) atIndex:9];
        for (int k = 0; k < POSE_GPU_MAX_SEGMENTS; k++) {
          /* Unused slots get the first segment's weights (never read). */
          const pose::IKChainSegment &segment = chain.segments[std::min<int>(
              k, segments.segments_num - 1)];
          size_t offset = 0;
          id<MTLBuffer> weights = wrap_for_stroke(
              s, &cache, segment.weights.data(), segment.weights.as_span().size_in_bytes(), offset);
          if (weights == nil) {
            return false;
          }
          [encoder setBuffer:weights offset:offset atIndex:20 + k];
        }
        return true;
      },
      &extra);
}

bool grids_rotate_brush(const Sculpt &sd,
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
  return orig_pass(
      sd,
      object,
      brush,
      float3(0.0f),
      node_mask,
      OrigKernel::Grab,
      [&](Shared & /*s*/, Bound &bound, id<MTLComputeCommandEncoder> /*encoder*/) {
        bound.params.mode = 1;
        bound.params.strength = angle;
        for (int i = 0; i < 3; i++) {
          bound.params.plane[i] = axis[i];
        }
        return true;
      });
}

bool grids_layer_brush(const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const MutableSpan<float> displacement,
                       const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr ||
      displacement.size() != ss.subdiv_ccg->positions.size() ||
      ((brush.flag & BRUSH_FRONTFACE) && ss.subdiv_ccg->normals.is_empty()))
  {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  return orig_pass(
      sd,
      object,
      brush,
      float3(0.0f),
      node_mask,
      OrigKernel::Layer,
      [&](Shared &s, Bound &bound, id<MTLComputeCommandEncoder> encoder) {
        /* Front faces read the current normals (as the brush's dense path does). */
        size_t displacement_offset = 0;
        id<MTLBuffer> displacements = wrap_for_stroke(
            s, &cache, displacement.data(), displacement.size_in_bytes(), displacement_offset);
        if (displacements == nil) {
          return false;
        }
        [encoder setBuffer:bound.normals offset:bound.normals_offset atIndex:8];
        [encoder setBuffer:displacements offset:displacement_offset atIndex:9];
        bound.params.strength = cache.bstrength;
        bound.params.height = brush.height;
        /* No persistent base here: offset, never reset. */
        bound.params.mode = 0;
        return true;
      });
}

bool grids_draw_sharp_brush(const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            const float3 &offset,
                            const IndexMask &node_mask)
{
  return orig_offset_brush(sd, object, brush, offset, node_mask, false);
}

bool grids_inflate_brush(const Sculpt &sd,
                         Object &object,
                         const Brush &brush,
                         const float3 &scale,
                         const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.subdiv_ccg == nullptr || ss.subdiv_ccg->normals.is_empty()) {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  tiles.allow_queue = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  if (!dispatch_brush(object, brush, tiles, scale, Pass::Offset, [&](Params &params) {
        params.mode = 1;
      }))
  {
    return false;
  }
  return true;
}

bool grids_clay_brush(const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float4 &plane,
                      const float strength,
                      const IndexMask &node_mask)
{
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  if (!dispatch_brush(object, brush, tiles, float3(0.0f), Pass::Offset, [&](Params &params) {
        params.mode = 2;
        for (int i = 0; i < 4; i++) {
          params.plane[i] = plane[i];
        }
        params.strength = strength;
      }))
  {
    return false;
  }
  return true;
}

bool grids_crease_brush(const Sculpt &sd,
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
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  const float3 &normal = ss.cache->sculpt_normal_symm;
  const float len_sq = math::length_squared(normal);
  /* #project_translations does nothing for a normal this short. */
  const float dot_factor = len_sq < std::numeric_limits<float>::epsilon() ? 0.0f :
                                                                            -math::rcp(len_sq);
  if (!dispatch_brush(object, brush, tiles, offset, Pass::Offset, [&](Params &params) {
        params.mode = 3;
        for (int i = 0; i < 3; i++) {
          params.plane[i] = normal[i];
        }
        params.plane[3] = dot_factor;
        params.strength = strength;
      }))
  {
    return false;
  }
  return true;
}

bool grids_topology_slide_brush(const Sculpt &sd,
                                Object &object,
                                const Brush &brush,
                                const IndexMask &node_mask,
                                const GridsEdgeTranslations edge_translations)
{
  SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.subdiv_ccg == nullptr || (brush.flag & BRUSH_FRONTFACE)) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<bke::pbvh::GridsNode> nodes = bke::object::pbvh_get(object)
                                               ->nodes<bke::pbvh::GridsNode>();
  /* #calc_translation_directions. */
  const float3 drag_dir = math::normalize(cache.location_symm - cache.last_location_symm);
  Array<Vector<float3>> edge_moves;
  id<MTLBuffer> apply_tasks = nil;
  id<MTLBuffer> scratch = nil;
  int64_t tile_count = 0;

  const auto before = [&](Shared &s,
                     Bound &bound,
                     id<MTLComputeCommandEncoder> /*encoder*/,
                     const GridsDabTiles &tiles) {
    tile_count = tiles.tasks.size() / 2;
    const size_t scratch_size = size_t(tile_count) * TILE_THREADS * 3 * sizeof(float);
    if (s.moves_scratch == nil || s.moves_scratch.length < scratch_size) {
      s.moves_scratch = nil;
      s.moves_scratch = [s.device newBufferWithLength:scratch_size
                                              options:MTLResourceStorageModePrivate];
      if (s.moves_scratch == nil) {
        return false;
      }
    }
    scratch = s.moves_scratch;
    /* The grid-edge vertices' moves, from the positions before the dab (the GPU applies its own
     * moves only after it has computed them all). */
    edge_moves.reinitialize(tiles.node_indices.size());
    edge_translations(tiles, edge_moves);
    /* The tasks with the grids' own indices, for applying the moves. */
    Vector<uint32_t> tasks = tiles.tasks;
    for (const int64_t k : tiles.node_indices.index_range()) {
      const Span<int> grids = nodes[tiles.node_indices[k]].grids();
      for (int64_t t = tiles.node_first[k]; t < tiles.node_first[k + 1]; t++) {
        tasks[t * 2] = uint32_t(grids[tasks[t * 2]]);
      }
    }
    apply_tasks = [s.device newBufferWithBytes:tasks.data()
                                        length:tasks.size() * sizeof(uint32_t)
                                       options:MTLResourceStorageModeShared];
    if (apply_tasks == nil) {
      return false;
    }
    bound.params.strength = cache.bstrength;
    bound.params.mode = int(brush.slide_deform_type);
    for (int i = 0; i < 3; i++) {
      bound.params.offset[i] = drag_dir[i];
    }
    return true;
  };
  const auto node = [&](id<MTLComputeCommandEncoder> encoder, const GridsDabTiles &tiles, int64_t k) {
    [encoder setBuffer:scratch
                offset:size_t(tiles.node_first[k]) * TILE_THREADS * 3 * sizeof(float)
               atIndex:9];
  };
  const auto after = [&](Shared &s, id<MTLComputeCommandEncoder> encoder) {
    /* A serial encoder: the moves are all written before they are applied. */
    [encoder setComputePipelineState:s.apply_pipeline];
    [encoder setBuffer:apply_tasks offset:0 atIndex:3];
    [encoder setBuffer:scratch offset:0 atIndex:6];
    [encoder dispatchThreadgroups:MTLSizeMake(tile_count, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
  };
  const auto done = [&](const GridsDabTiles &tiles) {
    MutableSpan<float3> positions = subdiv_ccg.positions;
    threading::parallel_for(tiles.node_indices.index_range(), 1, [&](const IndexRange range) {
      for (const int64_t k : range) {
        const Span<int> grids = nodes[tiles.node_indices[k]].grids();
        const Span<int> edge_verts = tiles.node_edge_verts[k];
        const Span<float3> translations = edge_moves[k];
        if (translations.size() != edge_verts.size()) {
          continue;
        }
        for (const int64_t i : edge_verts.index_range()) {
          const int node_vert = edge_verts[i];
          positions[grids[node_vert / key.grid_area] * key.grid_area +
                    node_vert % key.grid_area] += translations[i];
        }
      }
    });
  };
  /* The hooks are named: a #FunctionRef doesn't keep its function alive. */
  OrigPassExtra extra;
  extra.with_edge_verts = true;
  extra.before = before;
  extra.node = node;
  extra.after = after;
  extra.done = done;
  return orig_pass(sd, object, brush, float3(0.0f), node_mask, OrigKernel::Slide, {}, &extra);
}

bool grids_snake_hook_brush(const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            const float3 &grab_delta,
                            const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || brush.snake_hook_deform_type == BRUSH_SNAKE_HOOK_DEFORM_ELASTIC) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  if (!dispatch_brush(object, brush, tiles, grab_delta, Pass::SnakeHook, [&](Params &params) {
        params.strength = cache.bstrength;
        if (brush.crease_pinch_factor != 0.5f) {
          /* #sculpt_project_v3_cache_init on the grab delta, #calc_pinch_influence. */
          const float len_sq = math::length_squared(grab_delta);
          params.project_inv = len_sq > FLT_EPSILON ? -1.0f / len_sq : 0.0f;
          params.pinch = 2.0f * (0.5f - brush.crease_pinch_factor) * math::length(grab_delta) /
                         cache.radius;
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
      }))
  {
    return false;
  }
  return true;
}

bool grids_clay_thumb_brush(const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            const float4 &plane,
                            const float strength,
                            const IndexMask &node_mask)
{
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  if (!dispatch_brush(object, brush, tiles, float3(0.0f), Pass::Offset, [&](Params &params) {
        params.mode = 5;
        for (int i = 0; i < 4; i++) {
          params.plane[i] = plane[i];
        }
        params.strength = strength;
      }))
  {
    return false;
  }
  return true;
}

bool grids_multiplane_scrape_brush(const Sculpt &sd,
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
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  if (!dispatch_brush(object, brush, tiles, float3(0.0f), Pass::Multiplane, [&](Params &params) {
        set_mat(params, mat);
        for (int i = 0; i < 4; i++) {
          params.plane[i] = plane_0[i];
          params.plane2[i] = plane_1[i];
        }
        params.use_side_filter = angle >= 0.0f ? 1 : 0;
        /* #filter_plane_trim_limit_factors. */
        params.use_plane_trim = (brush.flag & BRUSH_PLANE_TRIM) ? 1 : 0;
        params.trim_limit_sq = cache.radius_squared * cache.plane_trim_squared;
        params.strength = strength;
      }))
  {
    return false;
  }
  return true;
}

bool grids_multiplane_sample(const Sculpt &sd,
                             Object &object,
                             const Brush &brush,
                             const float4x4 &mat,
                             const IndexMask &node_mask,
                             GridsMultiplaneSample &r_sample)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  const StrokeCache &cache = *ss.cache;
  const float radius = cache.radius * brush.normal_radius_factor;
  GridsDabTiles tiles;
  if (!grids_dab_tiles(sd, object, brush, node_mask, cache.location_symm, radius, false, tiles)) {
    return false;
  }
  const int64_t tile_count = tiles.tasks.size() / 2;
  Array<float> tile_sums(tile_count * 16);
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s)) {
        return false;
      }
      Bound bound;
      if (!bind_grids(s, *ss.subdiv_ccg, cache, &brush, float3(0.0f), 1.0f, bound)) {
        return false;
      }
      /* The sample's sphere (#apply_hardness_to_distances and the curve with its radius). */
      bound.params.radius = radius;
      set_mat(bound.params, mat);
      id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tiles.tasks.data()
                                                        length:tiles.tasks.size() * sizeof(uint32_t)
                                                       options:MTLResourceStorageModeShared];
      id<MTLBuffer> sums_buffer = [s.device newBufferWithLength:tile_sums.as_span().size_in_bytes()
                                                        options:MTLResourceStorageModeShared];
      if (task_buffer == nil || sums_buffer == nil) {
        return false;
      }
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      set_bound(encoder, bound);
      [encoder setComputePipelineState:s.multiplane_sample_pipeline];
      [encoder setBuffer:task_buffer offset:0 atIndex:3];
      [encoder setBuffer:sums_buffer offset:0 atIndex:6];
      [encoder dispatchThreadgroups:MTLSizeMake(tile_count, 1, 1)
              threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return false;
      }
      memcpy(tile_sums.data(), sums_buffer.contents, tile_sums.as_span().size_in_bytes());
    }
  }
  /* The tiles' sums added in double (the CPU's order differs anyway). */
  double totals[14] = {};
  for (const int64_t t : IndexRange(tile_count)) {
    for (int i = 0; i < 14; i++) {
      totals[i] += tile_sums[t * 16 + i];
    }
  }
  for (int side = 0; side < 2; side++) {
    r_sample.area_cos[side] = float3(
        float(totals[side * 3]), float(totals[side * 3 + 1]), float(totals[side * 3 + 2]));
    r_sample.area_nos[side] = float3(float(totals[6 + side * 3]),
                                     float(totals[6 + side * 3 + 1]),
                                     float(totals[6 + side * 3 + 2]));
    r_sample.area_count[side] = int(totals[12 + side]);
  }
  return true;
}

bool grids_pinch_brush(const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float3 &stroke_x,
                       const float3 &stroke_z,
                       const IndexMask &node_mask)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr) {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, tiles)) {
    return false;
  }
  if (!dispatch_brush(object, brush, tiles, float3(0.0f), Pass::Offset, [&](Params &params) {
        params.mode = 4;
        for (int i = 0; i < 3; i++) {
          params.mat[i] = stroke_x[i];
          params.mat[3 + i] = stroke_z[i];
        }
        params.strength = ss.cache->bstrength;
      }))
  {
    return false;
  }
  return true;
}

bool grids_plane_brush(const Sculpt &sd,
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
  /* Radius 1 across, the height above the plane and the depth below. */
  float3 center;
  float radius;
  if (!local_box_sphere(mat,
                        float3(-1.0f, -1.0f, -std::max(depth, 0.0f)),
                        float3(1.0f, 1.0f, std::max(height, 0.0f)),
                        center,
                        radius))
  {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, center, radius, false, tiles)) {
    return false;
  }
  /* #calc_translations in `plane.cc`. */
  const float3 offset = -plane_normal * ss.cache->radius * strength;
  if (!dispatch_brush(object, brush, tiles, offset, Pass::Plane, [&](Params &params) {
        set_mat(params, mat);
        params.height = height;
        params.depth = depth;
      }))
  {
    return false;
  }
  return true;
}

bool grids_clay_strips_brush(const Sculpt &sd,
                             Object &object,
                             const Brush &brush,
                             const float4x4 &mat,
                             const float3 &offset,
                             const IndexMask &node_mask)
{
  /* The strip's box: -1..1 across, 0..1 up. */
  float3 center;
  float radius;
  if (!local_box_sphere(mat, float3(-1.0f, -1.0f, 0.0f), float3(1.0f, 1.0f, 1.0f), center, radius))
  {
    return false;
  }
  GridsDabTiles tiles;
  tiles.allow_automask = true;
  tiles.allow_texture = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, center, radius, false, tiles)) {
    return false;
  }
  if (!dispatch_brush(object, brush, tiles, offset, Pass::ClayStrips, [&](Params &params) {
        set_mat(params, mat);
        params.roundness = brush.tip_roundness;
        params.plane_trim = brush.plane_trim;
        params.use_plane_trim = (brush.flag & BRUSH_PLANE_TRIM) ? 1 : 0;
      }))
  {
    return false;
  }
  return true;
}

namespace {

/** The area sample's tiles (#grids_area_sums), ready to encode. */
struct AreaPass {
  Vector<uint32_t> tasks;
  Array<int64_t> node_first;
  int64_t tile_count = 0;
  AreaParams area{};
};

/** The tiles meeting the sample's sphere, node by node, and the kernel's parameters. False when
 * the GPU can't take the sample (fewer tiles than `min_tiles`, the switch). */
bool area_prepare(const Object &object,
                  const Span<GridsAreaSource> sources,
                  const GridsAreaParams &params,
                  AreaPass &r_pass,
                  const int64_t min_tiles = GPU_MIN_TILES)
{
  if (SHARIT_DEV_SWITCH("gpu_sculpt_off_")) {
    return false;
  }
  const SculptSession &ss = *object.runtime->sculpt_session;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size = key.grid_size;
  const int tiles = bke::pbvh::grid_tiles(grid_size);
  if (tiles < 1 || tiles > 0xffff) {
    return false;
  }
  const int tiles_per_grid = tiles * tiles;
  const float reach = std::max(params.use_center ? params.position_radius : 0.0f,
                               params.use_normal ? params.normal_radius : 0.0f);
  const float reach_sq = reach * reach * (1.0f + 1e-5f) + 1e-12f;

  const int64_t nodes_num = sources.size();
  Array<Vector<uint32_t>> node_tasks(nodes_num);
  threading::parallel_for(IndexRange(nodes_num), 1, [&](const IndexRange range) {
    for (const int k : range) {
      const GridsAreaSource &source = sources[k];
      Vector<uint32_t> &tasks = node_tasks[k];
      /* A node wholly inside the reach (its bounds' farthest corner within it) takes every tile:
       * each would pass the test below. */
      const Bounds<float3> &nb = source.node_bounds;
      const bool all_inside = nb.min[0] <= nb.max[0] &&
                              math::length_squared(math::max(
                                  math::abs(params.location - nb.min),
                                  math::abs(nb.max - params.location))) <= reach_sq;
      if (all_inside) {
        tasks.reserve(source.grids.size() * tiles_per_grid * 2);
      }
      for (const int i : source.grids.index_range()) {
        const uint32_t slot = uint32_t(source.node_local ? i : source.grids[i]);
        for (const int t : IndexRange(tiles_per_grid)) {
          if (!all_inside) {
            const Bounds<float3> &bounds = source.tile_bounds[i * tiles_per_grid + t];
            const float3 nearest = math::clamp(params.location, bounds.min, bounds.max);
            if (math::distance_squared(nearest, params.location) > reach_sq) {
              continue;
            }
          }
          tasks.append(slot);
          tasks.append(uint32_t(t % tiles) | (uint32_t(t / tiles) << 16));
        }
      }
    }
  });
  r_pass.node_first.reinitialize(nodes_num + 1);
  r_pass.node_first[0] = 0;
  for (const int k : IndexRange(nodes_num)) {
    r_pass.node_first[k + 1] = r_pass.node_first[k] + node_tasks[k].size() / 2;
  }
  r_pass.tile_count = r_pass.node_first[nodes_num];
  if (r_pass.tile_count < min_tiles) {
    return false;
  }
  r_pass.tasks.clear();
  r_pass.tasks.resize(r_pass.tile_count * 2);
  threading::parallel_for(IndexRange(nodes_num), 1, [&](const IndexRange range) {
    for (const int k : range) {
      std::copy_n(node_tasks[k].data(),
                  node_tasks[k].size(),
                  r_pass.tasks.data() + r_pass.node_first[k] * 2);
    }
  });
  AreaParams &area = r_pass.area;
  area = {};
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
  area.grid_size = grid_size;
  area.grid_area = key.grid_area;
  area.tiles = tiles;
  return true;
}

/** Called with the mutex held: the area pass into `encoder`, the tiles' sums into `sums` (16
 * floats a tile). Binds buffers 0, 1, 3, 4, 6. False when Metal refused an array. */
bool area_encode(Shared &s,
                 id<MTLComputeCommandEncoder> encoder,
                 const Object &object,
                 const Span<GridsAreaSource> sources,
                 const AreaPass &pass,
                 id<MTLBuffer> sums)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
  size_t grids_positions_offset = 0, grids_normals_offset = 0;
  id<MTLBuffer> grids_positions = wrap(s,
                                       s.positions,
                                       subdiv_ccg.positions.data(),
                                       subdiv_ccg.positions.as_span().size_in_bytes(),
                                       grids_positions_offset,
                                       ss.cache != nullptr);
  id<MTLBuffer> grids_normals = wrap(s,
                                     s.normals,
                                     subdiv_ccg.normals.data(),
                                     subdiv_ccg.normals.as_span().size_in_bytes(),
                                     grids_normals_offset,
                                     ss.cache != nullptr);
  id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:pass.tasks.data()
                                                    length:pass.tasks.size() * sizeof(uint32_t)
                                                   options:MTLResourceStorageModeShared];
  if (grids_positions == nil || grids_normals == nil || task_buffer == nil) {
    return false;
  }
  [encoder setComputePipelineState:s.area_pipeline];
  [encoder setBytes:&pass.area length:sizeof(pass.area) atIndex:4];
  /* The kernel only reads: the nodes' passes may overlap. */
  for (const int k : sources.index_range()) {
    const int64_t count = pass.node_first[k + 1] - pass.node_first[k];
    if (count == 0) {
      continue;
    }
    const GridsAreaSource &source = sources[k];
    if (source.node_local) {
      size_t positions_offset = 0, normals_offset = 0;
      id<MTLBuffer> positions = wrap_for_stroke(s,
                                                ss.cache,
                                                source.positions.data(),
                                                source.positions.size_in_bytes(),
                                                positions_offset);
      id<MTLBuffer> normals = wrap_for_stroke(s,
                                              ss.cache,
                                              source.normals.data(),
                                              source.normals.size_in_bytes(),
                                              normals_offset);
      if (positions == nil || normals == nil) {
        return false;
      }
      [encoder setBuffer:positions offset:positions_offset atIndex:0];
      [encoder setBuffer:normals offset:normals_offset atIndex:1];
    }
    else {
      [encoder setBuffer:grids_positions offset:grids_positions_offset atIndex:0];
      [encoder setBuffer:grids_normals offset:grids_normals_offset atIndex:1];
    }
    [encoder setBuffer:task_buffer offset:pass.node_first[k] * 2 * sizeof(uint32_t) atIndex:3];
    [encoder setBuffer:sums offset:pass.node_first[k] * 16 * sizeof(float) atIndex:6];
    [encoder dispatchThreadgroups:MTLSizeMake(count, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
  }
  return true;
}

}  // namespace

bool grids_area_sums(const Object &object,
                     const Span<GridsAreaSource> sources,
                     const GridsAreaParams &params,
                     GridsAreaSums &r_sums)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  AreaPass pass;
  {
    bke::sculpt_timing::Scope setup_timing(bke::sculpt_timing::AreaSetup);
    if (!area_prepare(object, sources, params, pass)) {
      return false;
    }
  }
  const int64_t tile_count = pass.tile_count;
  /* The tiles' sums, read where the GPU wrote them. */
  id<MTLBuffer> sums_buffer = nil;
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s)) {
        return false;
      }
      if (ss.cache) {
        note_stroke(s, *ss.cache);
      }
      sums_buffer = [s.device newBufferWithLength:tile_count * 16 * sizeof(float)
                                          options:MTLResourceStorageModeShared];
      if (sums_buffer == nil) {
        return false;
      }
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      const bool encoded = area_encode(s, encoder, object, sources, pass, sums_buffer);
      [encoder endEncoding];
      if (!encoded) {
        return false;
      }
      const CFTimeInterval committed = CACurrentMediaTime();
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return false;
      }
      if (bke::sculpt_timing::enabled()) {
        bke::sculpt_timing::g_totals.area_wait_seconds += CACurrentMediaTime() - committed;
        bke::sculpt_timing::g_totals.area_exec_seconds += std::max(
            0.0, command_buffer.GPUEndTime - command_buffer.GPUStartTime);
      }
    }
  }
  const float *tile_sums = static_cast<const float *>(sums_buffer.contents);
  const double reduce_start = bke::sculpt_timing::enabled() ? CACurrentMediaTime() : 0.0;

  /* The tiles' sums added (in double: the order differs from the CPU's anyway). */
  struct Totals {
    double values[16] = {};
  };
  const Totals totals = threading::parallel_reduce(
      IndexRange(tile_count),
      4096,
      Totals{},
      [&](const IndexRange range, Totals totals) {
        for (const int64_t t : range) {
          for (int i = 0; i < 16; i++) {
            totals.values[i] += tile_sums[t * 16 + i];
          }
        }
        return totals;
      },
      [](const Totals &a, const Totals &b) {
        Totals joined;
        for (int i = 0; i < 16; i++) {
          joined.values[i] = a.values[i] + b.values[i];
        }
        return joined;
      });
  if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.area_reduce_seconds += CACurrentMediaTime() - reduce_start;
  }
  const double *v = totals.values;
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

namespace {

/** Matches `NormalParams` in the kernel source. */
struct NormalParams {
  float object_to_world[9];
  float world_to_object[9];
  float axis_1[3];
  float angle_1;
  float axis_2[3];
  float angle_2;
  float radius;
  float scale[3];
  float bstrength;
  uint32_t tile_count;
};

/**
 * A sculpt normal left to the GPU (#grids_defer_sculpt_normal): the area sample's sources and
 * tiles and the brush's tiles, chosen when it was deferred, used by the dab's brush pass in the
 * same stroke step.
 */
struct DeferredNormal {
  bool active = false;
  const Object *object = nullptr;
  const StrokeCache *cache = nullptr;
  Array<GridsAreaSource> sources;
  AreaPass area;
  GridsDabTiles tiles;
};

DeferredNormal &deferred_normal()
{
  static DeferredNormal deferred;
  return deferred;
}

}  // namespace

bool grids_defer_sculpt_normal(const Sculpt &sd,
                               Object &object,
                               const Brush &brush,
                               const IndexMask &node_mask,
                               const Span<GridsAreaSource> sources,
                               const GridsAreaParams &params)
{
  DeferredNormal &deferred = deferred_normal();
  deferred = {};
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.cache->vc == nullptr || ss.cache->vc->rv3d == nullptr ||
      ss.cache->vc->obact == nullptr)
  {
    return false;
  }
  /* The brush's tiles (as #grids_offset_brush chooses them) and the sample's: both must go to
   * the GPU, or neither is deferred. */
  deferred.tiles.allow_automask = true;
  deferred.tiles.allow_texture = true;
  deferred.tiles.allow_queue = true;
  if (!grids_dab_tiles(sd, object, brush, node_mask, false, deferred.tiles)) {
    deferred = {};
    return false;
  }
  if (!area_prepare(object, sources, params, deferred.area)) {
    deferred = {};
    return false;
  }
  deferred.sources = sources;
  deferred.object = &object;
  deferred.cache = ss.cache;
  deferred.active = true;
  return true;
}

bool grids_sculpt_normal_deferred(const Object &object)
{
  const DeferredNormal &deferred = deferred_normal();
  return deferred.active && deferred.object == &object &&
         deferred.cache == object.runtime->sculpt_session->cache;
}

void grids_cancel_deferred_normal()
{
  deferred_normal() = {};
}

namespace {
bool draw_deferred_impl(Object &object, const Brush &brush);
}

bool grids_draw_deferred(Object &object, const Brush &brush)
{
  if (draw_deferred_impl(object, brush)) {
    return true;
  }
  /* The CPU path follows (the normal, then the brush). */
  queue_drain(true);
  return false;
}

namespace {

bool draw_deferred_impl(Object &object, const Brush &brush)
{
  DeferredNormal deferred = std::move(deferred_normal());
  deferred_normal() = {};
  if (!deferred.active || deferred.object != &object) {
    return false;
  }
  SculptSession &ss = *object.runtime->sculpt_session;
  StrokeCache &cache = *ss.cache;
  if (&cache != deferred.cache) {
    return false;
  }
  GridsDabTiles &tiles = deferred.tiles;

  /* #tilt_apply_to_normal's parameters and Draw's offset scale. */
  NormalParams np{};
  const float4x4 &object_to_world = cache.vc->obact->object_to_world();
  const float4x4 &world_to_object = cache.vc->obact->world_to_object();
  for (int col = 0; col < 3; col++) {
    for (int row = 0; row < 3; row++) {
      np.object_to_world[col * 3 + row] = object_to_world[col][row];
      np.world_to_object[col * 3 + row] = world_to_object[col][row];
    }
  }
  const float4x4 view_inverse(cache.vc->rv3d->viewinv);
  /* As #tilt_apply_to_normal (the same expression, the same rounding). */
  constexpr float tilt_sensitivity = 0.7f;
  const float rot_max = M_PI_2 * brush.tilt_strength_factor * tilt_sensitivity;
  const float3 axis_1 = view_inverse.x_axis();
  const float3 axis_2 = view_inverse.y_axis();
  for (int i = 0; i < 3; i++) {
    np.axis_1[i] = axis_1[i];
    np.axis_2[i] = axis_2[i];
    np.scale[i] = cache.scale[i];
  }
  np.angle_1 = cache.tilt.y * rot_max;
  np.angle_2 = cache.tilt.x * rot_max;
  np.radius = cache.radius;
  np.bstrength = cache.bstrength;
  np.tile_count = uint32_t(deferred.area.tile_count);

  FinishPass finish;
  if (!tiles.queued) {
    finish_prepare(object, tiles, finish);
  }
  bool gpu_bounds = false;
  bool queued = false;
  float result[8];
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      if (!shared_ensure(s)) {
        return false;
      }
      Bound bound;
      if (!bind_grids(s, *ss.subdiv_ccg, cache, &brush, float3(0.0f), 1.0f, bound)) {
        return false;
      }
      bound.params.offset_from_gpu = 1;
      if (cache.automasking && !fill_automask(s, object, tiles, false, bound)) {
        return false;
      }
      if (!bind_texture(s, object, brush, true, bound)) {
        return false;
      }
      id<MTLBuffer> sums = [s.device newBufferWithLength:deferred.area.tile_count * 16 *
                                                         sizeof(float)
                                                 options:MTLResourceStorageModePrivate];
      id<MTLBuffer> result_buffer = [s.device newBufferWithLength:sizeof(result)
                                                          options:MTLResourceStorageModeShared];
      id<MTLBuffer> task_buffer = tiles.queued ?
                                      nil :
                                      [s.device newBufferWithBytes:tiles.tasks.data()
                                                            length:tiles.tasks.size() *
                                                                   sizeof(uint32_t)
                                                           options:MTLResourceStorageModeShared];
      if (sums == nil || result_buffer == nil || (task_buffer == nil && !tiles.queued)) {
        return false;
      }
      id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
      /* The area sample, its normal and Draw's offset, the brush, the bounds: one submission (a
       * serial encoder: each dispatch sees the last one's writes). */
      if (!area_encode(s, encoder, object, deferred.sources, deferred.area, sums)) {
        [encoder endEncoding];
        return false;
      }
      [encoder setComputePipelineState:s.area_normal_pipeline];
      [encoder setBuffer:sums offset:0 atIndex:6];
      [encoder setBytes:&np length:sizeof(np) atIndex:4];
      [encoder setBuffer:result_buffer offset:0 atIndex:11];
      const NSUInteger group = std::min<NSUInteger>(
          1024, s.area_normal_pipeline.maxTotalThreadsPerThreadgroup);
      [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1)
              threadsPerThreadgroup:MTLSizeMake(group, 1, 1)];
      set_bound(encoder, bound);
      [encoder setBuffer:result_buffer offset:0 atIndex:11];
      if (tiles.queued) {
        /* Queued: the brush over the tiles the GPU picks, without waiting (#queue_encode). The
         * sculpt normal is read back when the queue drains. */
        queued = queue_prepare(s, object, tiles) &&
                 queue_encode(s, encoder, tiles, s.offset_pipeline);
        [encoder endEncoding];
        if (queued) {
          queue_commit(command_buffer);
          dab_queue().normal_result = result_buffer;
        }
      }
      else {
      [encoder setComputePipelineState:s.offset_pipeline];
      [encoder setBuffer:task_buffer offset:0 atIndex:3];
      [encoder dispatchThreadgroups:MTLSizeMake(tiles.tasks.size() / 2, 1, 1)
              threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
      const bool bounds_encoded = finish_encode(s, encoder, finish);
      [encoder endEncoding];
      commit_and_wait(command_buffer);
      if (command_buffer.error != nil) {
        return false;
      }
      memcpy(result, result_buffer.contents, sizeof(result));
      gpu_bounds = bounds_encoded;
      }
    }
  }
  if (tiles.queued) {
    return queued;
  }
  /* The sculpt normal as #update_sculpt_normal sets it (the first symmetry pass). */
  cache.sculpt_normal = float3(result[0], result[1], result[2]);
  cache.sculpt_normal_symm = cache.sculpt_normal;
  finish_complete(object, tiles, finish, gpu_bounds);
  return true;
}

}  // namespace

namespace {

/** Matches `StripParams` in the kernel source. */
struct StripParams {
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
  float bstrength;
  float tip_scale_x;
  int32_t flip;
  uint32_t tile_count;
  int32_t pad;
};

/** A Clay Strips plane left to the GPU (#grids_defer_clay_strips_plane). */
struct DeferredStrips {
  bool active = false;
  const Object *object = nullptr;
  const StrokeCache *cache = nullptr;
  Array<GridsAreaSource> sources;
  AreaPass area;
  GridsDabTiles tiles;
  /** One value a grid of `tiles.queue_grids`: not of a node undo was pushed for. Empty: none. */
  Vector<uint32_t> fringe;
  float displace = 0.0f;
};

DeferredStrips &deferred_strips()
{
  static DeferredStrips deferred;
  return deferred;
}

}  // namespace

bool grids_defer_clay_strips_plane(const Sculpt &sd,
                                   Object &object,
                                   const Brush &brush,
                                   const IndexMask &node_mask,
                                   const IndexMask &undo_mask,
                                   const Span<GridsAreaSource> sources,
                                   const GridsAreaParams &params,
                                   const float displace)
{
  DeferredStrips &deferred = deferred_strips();
  deferred = {};
  const SculptSession &ss = *object.runtime->sculpt_session;
  if (ss.cache == nullptr || ss.cache->vc == nullptr || ss.cache->vc->rv3d == nullptr ||
      ss.cache->vc->obact == nullptr)
  {
    return false;
  }
  /* The brush's tiles: every tile of the nodes, the GPU picks the reached ones by the strip's
   * sphere (#queue_encode). The sample's tiles. Both on the GPU, or neither. */
  if (!dab_tiles_select(sd,
                        object,
                        brush,
                        node_mask,
                        ss.cache->location_symm,
                        0.0f,
                        false,
                        {},
                        true,
                        deferred.tiles))
  {
    deferred = {};
    return false;
  }
  /* The GPU takes the dab when the brush's tiles are worth its round trip (#GPU_MIN_TILES): they
   * aren't known here (the GPU picks them), so they are estimated from the sample's, by the
   * squared ratio of the strip's reach (#local_box_sphere of its box) to the sample's. */
  const float sample_reach = std::max(params.position_radius, params.normal_radius);
  const float strip_reach_sq = ss.cache->radius * ss.cache->radius *
                               (1.25f + brush.tip_scale_x * brush.tip_scale_x);
  const float ratio_sq = sample_reach > 0.0f ?
                             std::max(strip_reach_sq / (sample_reach * sample_reach), 1.0f) :
                             1.0f;
  const int64_t min_tiles = std::max<int64_t>(1, int64_t(float(GPU_MIN_TILES) / ratio_sq));
  if (!area_prepare(object, sources, params, deferred.area, min_tiles)) {
    deferred = {};
    return false;
  }
  if (undo_mask.size() != node_mask.size()) {
    /* The grids of the nodes outside the undo mask (in the order of the list). */
    const Span<bke::pbvh::GridsNode> nodes =
        bke::object::pbvh_get(object)->nodes<bke::pbvh::GridsNode>();
    BitVector<> in_undo(nodes.size(), false);
    undo_mask.foreach_index([&](const int i) { in_undo[i].set(); });
    deferred.fringe.reserve(deferred.tiles.queue_grids.size());
    for (const int n : deferred.tiles.node_indices) {
      deferred.fringe.append_n_times(in_undo[n] ? 0u : 1u, nodes[n].grids().size());
    }
    if (deferred.fringe.size() != deferred.tiles.queue_grids.size()) {
      deferred = {};
      return false;
    }
  }
  deferred.sources = sources;
  deferred.object = &object;
  deferred.cache = ss.cache;
  deferred.displace = displace;
  deferred.active = true;
  return true;
}

/* Development (`gpu_grids_log_`): a hash of the grids' positions and normals, with `what`, as a
 * log line. */
void dev_log_grids(const SubdivCCG &subdiv_ccg, const char *what)
{
  if (!SHARIT_DEV_SWITCH("gpu_grids_log_")) {
    return;
  }
  char line[256];
  snprintf(line,
           sizeof(line),
           "grids %s positions=%016llx normals=%016llx",
           what,
           (unsigned long long)dev_hash(subdiv_ccg.positions.data(),
                                        subdiv_ccg.positions.as_span().size_in_bytes()),
           (unsigned long long)dev_hash(subdiv_ccg.normals.data(),
                                        subdiv_ccg.normals.as_span().size_in_bytes()));
  declined(line);
}

void grids_cancel_deferred_strips()
{
  deferred_strips() = {};
}

StripsDab grids_clay_strips_deferred(Object &object,
                                     const Brush &brush,
                                     Vector<int> &r_reach_nodes,
                                     float3 &r_plane_normal,
                                     float3 &r_plane_center)
{
  DeferredStrips deferred = std::move(deferred_strips());
  deferred_strips() = {};
  r_reach_nodes.clear();
  if (!deferred.active || deferred.object != &object) {
    return StripsDab::Declined;
  }
  SculptSession &ss = *object.runtime->sculpt_session;
  StrokeCache &cache = *ss.cache;
  if (&cache != deferred.cache) {
    return StripsDab::Declined;
  }
  r_reach_nodes.extend(deferred.tiles.node_indices.as_span());
  StripParams sp{};
  const float4x4 &object_to_world = cache.vc->obact->object_to_world();
  const float4x4 &world_to_object = cache.vc->obact->world_to_object();
  for (int col = 0; col < 3; col++) {
    for (int row = 0; row < 3; row++) {
      sp.object_to_world[col * 3 + row] = object_to_world[col][row];
      sp.world_to_object[col * 3 + row] = world_to_object[col][row];
    }
  }
  const float4x4 view_inverse(cache.vc->rv3d->viewinv);
  /* As #tilt_apply_to_normal (the same expression, the same rounding). */
  constexpr float tilt_sensitivity = 0.7f;
  const float rot_max = M_PI_2 * brush.tilt_strength_factor * tilt_sensitivity;
  const float3 axis_1 = view_inverse.x_axis();
  const float3 axis_2 = view_inverse.y_axis();
  for (int i = 0; i < 3; i++) {
    sp.axis_1[i] = axis_1[i];
    sp.axis_2[i] = axis_2[i];
    sp.location[i] = cache.location_symm[i];
    sp.scale[i] = cache.scale[i];
    sp.grab_delta[i] = cache.grab_delta_symm[i];
  }
  sp.angle_1 = cache.tilt.y * rot_max;
  sp.angle_2 = cache.tilt.x * rot_max;
  sp.radius = cache.radius;
  sp.displace = deferred.displace;
  sp.bstrength = cache.bstrength;
  sp.tip_scale_x = brush.tip_scale_x;
  sp.flip = cache.bstrength < 0.0f ? 1 : 0;
  sp.tile_count = uint32_t(deferred.area.tile_count);

  GridsDabTiles &tiles = deferred.tiles;
  id<MTLBuffer> result_buffer = nil;
  bool committed = false;
  {
    bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
    Shared &s = shared();
    std::lock_guard lock(s.mutex);
    @autoreleasepool {
      Bound bound;
      if (shared_ensure(s) && s.strip_plane_pipeline != nil &&
          bind_grids(s, *ss.subdiv_ccg, cache, &brush, float3(0.0f), 1.0f, bound) &&
          bind_texture(s, object, brush, true, bound) && queue_prepare(s, object, tiles))
      {
        bound.params.roundness = brush.tip_roundness;
        bound.params.plane_trim = brush.plane_trim;
        bound.params.use_plane_trim = (brush.flag & BRUSH_PLANE_TRIM) ? 1 : 0;
        bound.params.offset_from_gpu = 1;
        id<MTLBuffer> sums = [s.device
            newBufferWithLength:deferred.area.tile_count * 16 * sizeof(float)
                        options:MTLResourceStorageModePrivate];
        result_buffer = [s.device newBufferWithLength:32 * sizeof(float)
                                              options:MTLResourceStorageModeShared];
        if (sums != nil && result_buffer != nil) {
          id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
          id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
          /* The sample, the plane, the cull, the brush, the bounds: one submission (a serial
           * encoder: each dispatch sees the last one's writes). */
          if (area_encode(s, encoder, object, deferred.sources, deferred.area, sums)) {
            [encoder setComputePipelineState:s.strip_plane_pipeline];
            [encoder setBuffer:sums offset:0 atIndex:6];
            [encoder setBytes:&sp length:sizeof(sp) atIndex:4];
            [encoder setBuffer:result_buffer offset:0 atIndex:11];
            const NSUInteger group = std::min<NSUInteger>(
                1024, s.strip_plane_pipeline.maxTotalThreadsPerThreadgroup);
            [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1)
                    threadsPerThreadgroup:MTLSizeMake(group, 1, 1)];
            set_bound(encoder, bound);
            [encoder setBuffer:result_buffer offset:0 atIndex:11];
            committed = queue_encode(
                s, encoder, tiles, s.clay_strips_pipeline, true, deferred.fringe);
          }
          [encoder endEncoding];
          if (committed) {
            queue_commit(command_buffer);
          }
        }
      }
    }
  }
  if (committed && !SHARIT_DEV_SWITCH("gpu_strips_poll_off_")) {
    /* A short poll before the drain's sleep, as #commit_and_wait: at the usual radii the dab is
     * done sooner than the thread would be woken. (The dev switch: no poll, a control.) */
    id<MTLCommandBuffer> last = dab_queue().last;
    const CFTimeInterval polled = CACurrentMediaTime();
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(2);
    while (last.status < MTLCommandBufferStatusCompleted &&
           std::chrono::steady_clock::now() < deadline)
    {
    }
    if (bke::sculpt_timing::enabled()) {
      bke::sculpt_timing::g_totals.gpu_wait_seconds += CACurrentMediaTime() - polled;
    }
  }
  /* Waits for it and completes it (the moved tiles, the bounds); undoes the nodes' ownership when
   * nothing was committed. */
  queue_drain(true);
  if (!committed) {
    declined("strips plane refused");
    return StripsDab::Declined;
  }
  /* As #calc_brush_plane (the sample's center, its normal) and #update_sculpt_normal (the
   * plane's normal, when there is a plane). */
  const float *result = static_cast<const float *>(result_buffer.contents);
  cache.last_center = float3(result[4], result[5], result[6]);
  if (result[3] != 0.0f) {
    cache.sculpt_normal = float3(result[0], result[1], result[2]);
    cache.sculpt_normal_symm = cache.sculpt_normal;
  }
  else {
    cache.sculpt_normal = float3(result[28], result[29], result[30]);
    return StripsDab::Done;
  }
  if (!deferred.fringe.is_empty() && result[31] != 0.0f) {
    /* Nothing moved: the plane for the unfused dab (as #clay_strips::calc_node_mask displaces
     * it). */
    r_plane_normal = cache.sculpt_normal;
    r_plane_center = cache.last_center + r_plane_normal * cache.scale * deferred.displace;
    declined("strips reach past the undo nodes");
    return StripsDab::Refused;
  }
  return StripsDab::Done;
}

namespace {

/** Normals of fewer tiles than this stay on the CPU (measured: it makes a few thousand tiles'
 * normals in about the GPU's round trip). */
constexpr int64_t GPU_MIN_NORMAL_TILES = 4096;

/** #subdiv_ccg_gpu_tile_normals. */
bool tile_normals(SubdivCCG &subdiv_ccg, const Span<uint32_t> tasks)
{
  const int64_t tile_count = tasks.size() / 2;
  if (tile_count < GPU_MIN_NORMAL_TILES || subdiv_ccg.normals.is_empty() ||
      SHARIT_DEV_SWITCH("gpu_sculpt_off_"))
  {
    return false;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int tiles = bke::pbvh::grid_tiles(key.grid_size);
  if (tiles < 1 || tiles > 0xffff || key.grid_size < 5) {
    return false;
  }
  bke::sculpt_timing::Scope kernel_timing(bke::sculpt_timing::GpuKernel);
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  @autoreleasepool {
    /* (-=S=- 12-09: until the kernels are taken up #shared_ensure declines and the CPU makes
     * the normals; this call used to compile them, on the main thread.) */
    if (!shared_ensure(s)) {
      return false;
    }
    size_t positions_offset = 0, normals_offset = 0;
    id<MTLBuffer> positions = wrap(s,
                                   s.positions,
                                   subdiv_ccg.positions.data(),
                                   subdiv_ccg.positions.as_span().size_in_bytes(),
                                   positions_offset);
    id<MTLBuffer> normals = wrap(s,
                                 s.normals,
                                 subdiv_ccg.normals.data(),
                                 subdiv_ccg.normals.as_span().size_in_bytes(),
                                 normals_offset);
    if (positions == nil || normals == nil) {
      return false;
    }
    Params params{};
    params.grid_size = key.grid_size;
    params.grid_area = key.grid_area;
    params.tiles = tiles;
    id<MTLBuffer> task_buffer = [s.device newBufferWithBytes:tasks.data()
                                                      length:tasks.size_in_bytes()
                                                     options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> command_buffer = [s.queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command_buffer computeCommandEncoder];
    [encoder setComputePipelineState:s.normals_pipeline];
    [encoder setBuffer:positions offset:positions_offset atIndex:0];
    [encoder setBuffer:normals offset:normals_offset atIndex:1];
    [encoder setBuffer:task_buffer offset:0 atIndex:3];
    [encoder setBytes:&params length:sizeof(params) atIndex:4];
    [encoder dispatchThreadgroups:MTLSizeMake(tile_count, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(9, 9, 1)];
    [encoder endEncoding];
    commit_and_wait(command_buffer);
    return command_buffer.error == nil;
  }
}

/** The hook set when the app starts. */
struct RegisterTileNormals {
  RegisterTileNormals()
  {
    subdiv_ccg_gpu_tile_normals = tile_normals;
    /* -=S=- (12-09): the kernels are compiled on their own thread a moment after the app's
     * first frame, long before anything needs them. */
    kernels_compile_when_app_draws(kernels_compile_begin, 1.5);
  }
} register_tile_normals;

}  // namespace

/* (`sculpt_gpu_warm.hh`; called by the mesh module's #mesh_stroke_begin.) */
void grids_kernels_stroke_begin()
{
  Shared &s = shared();
  std::lock_guard lock(s.mutex);
  s.stroke_begun = true;
  kernels_take_up(s);
}

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

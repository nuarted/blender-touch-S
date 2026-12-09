/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: sculpting on the GPU, dense meshes (pbvh `Type::Mesh`). See `sculpt_gpu.hh` for the
 * multires side and "Top priority: GPU sculpting" in `SHARiT_IOS_PLAN.md`.
 *
 * The mesh's position array (and normals, mask, hide flags and topology arrays) are wrapped as
 * Metal buffers where they are, without a copy. A dab's vertices come from the BVH nodes
 * (#bke::pbvh::MeshNode::verts), kept as one list per BVH tree. Each entry point returns false
 * when it can't take the dab (shape keys, deforming modifiers, a setting the kernels don't do, a
 * dab too small to be worth the GPU, no Metal, or the switch `Documents/gpu_sculpt_off_<n>`
 * holding "on"); the brush then runs its CPU path as before. On true the positions and the nodes'
 * bounds are updated; the brush tags the nodes and flushes the bounds to the parents as usual.
 */

#pragma once

#include "BLI_function_ref.hh"
#include "BLI_index_mask.hh"
#include "BLI_math_matrix_types.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_span.hh"

namespace blender {
struct Depsgraph;
struct KelvinletParams;
struct Object;
struct Sculpt;
struct Brush;
}  // namespace blender

namespace blender::ed::sculpt_paint::pose {
struct IKChain;
}

namespace blender::ed::sculpt_paint::gpu_sculpt {

/** Draw: each vertex moves by `offset` times its factor (mask, hide, front faces, distance,
 * hardness, the falloff curve, as #calc_factors_common_mesh_indexed computes it). */
bool mesh_offset_brush(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float3 &offset,
                       const IndexMask &node_mask);

/** Inflate: each vertex moves along its normal, scaled by `scale` per axis, by its factor. */
bool mesh_inflate_brush(const Depsgraph &depsgraph,
                        const Sculpt &sd,
                        Object &object,
                        const Brush &brush,
                        const float3 &scale,
                        const IndexMask &node_mask);

/** Clay: each vertex moves toward `plane` by `strength` and its factor. */
bool mesh_clay_brush(const Depsgraph &depsgraph,
                     const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const float4 &plane,
                     float strength,
                     const IndexMask &node_mask);

/**
 * Smooth (`smooth.cc`, #do_smooth_brush_mesh): for each strength, each vertex moves toward the
 * average of its neighbors (as #calc_vert_neighbors_interior lists them) by its factor times the
 * strength, all from the positions before the iteration. Dabs reaching mesh boundaries stay on the
 * CPU. The boundary info must be made (#boundary::ensure_boundary_info).
 */
bool mesh_smooth_brush(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       Span<float> strengths,
                       const IndexMask &node_mask);

/** Clay Strips: each vertex moves by `offset` times its factor, from its place in the strip's
 * space `mat` (as `clay_strips.cc` computes it). Not for the tube falloff. */
bool mesh_clay_strips_brush(const Depsgraph &depsgraph,
                            const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            const float4x4 &mat,
                            const float3 &offset,
                            const IndexMask &node_mask);

/** The Plane brush (Flatten, Fill and others), as `plane.cc` computes it. */
bool mesh_plane_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float4x4 &mat,
                      const float3 &plane_normal,
                      float strength,
                      float height,
                      float depth,
                      const IndexMask &node_mask);

/** Grab: the factor measured at the original positions and normals (the stroke's undo copy), with
 * silhouette, the move added to the current positions (as `grab.cc`). */
bool mesh_grab_brush(const Depsgraph &depsgraph,
                     const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const float3 &offset,
                     const IndexMask &node_mask);

/** Draw Sharp: Grab's measure (the original positions), Draw's offset. */
bool mesh_draw_sharp_brush(const Depsgraph &depsgraph,
                           const Sculpt &sd,
                           Object &object,
                           const Brush &brush,
                           const float3 &offset,
                           const IndexMask &node_mask);

/** Crease and Blob: pinched toward the brush's center by `strength` off the sculpt normal, plus
 * `offset` (as `crease.cc`). */
bool mesh_crease_brush(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float3 &offset,
                       float strength,
                       const IndexMask &node_mask);

/** Layer with the stroke's displacement factors (one per vertex; with a persistent base, its
 * stored ones), as `layer.cc` computes it. `base_positions` / `base_normals`: the persistent base
 * (by vertex), or empty without one. */
bool mesh_layer_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      MutableSpan<float> displacement,
                      Span<float3> base_positions,
                      Span<float3> base_normals,
                      const IndexMask &node_mask);

/** Topology Relax (`relax.cc`, #do_topology_relax_brush_mesh): `iterations` relax steps, each
 * from the positions before it (vertices on a mesh boundary on the CPU, with the stock rules). */
bool mesh_relax_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      float strength,
                      int iterations,
                      const IndexMask &node_mask);

/** Surface Smooth (`surface_smooth.cc`, #do_surface_smooth_brush_mesh) with the stroke's Laplacian
 * displacements (one per vertex). Each step's moves come from the positions before it (the CPU's
 * first step reads neighbors other threads are moving). */
bool mesh_surface_smooth_brush(const Depsgraph &depsgraph,
                               const Sculpt &sd,
                               Object &object,
                               const Brush &brush,
                               MutableSpan<float3> laplacian,
                               const IndexMask &node_mask);

/** Elastic Deform (`elastic_deform.cc`, #calc_faces): the Kelvinlet move of each vertex's original
 * position (every type), by its hide, mask and auto-masking factor, added to the current position;
 * Grab's pass and minimum. Off switch `gpu_dense_noelastic_`. */
bool mesh_elastic_deform_brush(const Depsgraph &depsgraph,
                               const Sculpt &sd,
                               Object &object,
                               const Brush &brush,
                               const KelvinletParams &kelvinlet,
                               const float3 &grab_delta,
                               const IndexMask &node_mask);

/** Pose (`sculpt_pose.cc`, #calc_mesh): each vertex to its original position plus the IK chain's
 * translation by its hide, mask and auto-masking factor (#POSE_GPU_MSL, shared with multires);
 * Grab's minimum. The geometry deform target only. Off switch `gpu_dense_nopose_`. */
bool mesh_pose_brush(const Depsgraph &depsgraph,
                     const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const pose::IKChain &chain,
                     const IndexMask &node_mask);

/** Snake Hook: the grab delta by the factor and strength, the pinch and the rake rotation; in the
 * elastic mode those at factor 1, scaled by the Kelvinlet (as `snake_hook.cc`). */
bool mesh_snake_hook_brush(const Depsgraph &depsgraph,
                           const Sculpt &sd,
                           Object &object,
                           const Brush &brush,
                           const float3 &grab_delta,
                           const IndexMask &node_mask);

/** Relax Slide's slide (`topology_slide.cc`): the factor at the original positions, each vertex
 * pulled along its neighbors in the slide's direction. All moves come from the positions before
 * the dab, then are applied (the CPU reads neighbors other threads are moving). */
bool mesh_slide_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const IndexMask &node_mask);

/**
 * Grab's restore (#restore_position_from_undo_step, dense meshes): every node with an undo copy
 * gets its original positions back, on the GPU. `r_node_mask` gets those nodes (the caller tags
 * them). False: restore on the CPU.
 */
bool mesh_restore_positions(const Depsgraph &depsgraph,
                            Object &object,
                            IndexMask &r_node_mask,
                            IndexMaskMemory &memory);

/** Pinch: toward the brush's center along the stroke's x and z axes, by the factor and `strength`
 * (as `pinch.cc`). */
bool mesh_pinch_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float3 &stroke_x,
                      const float3 &stroke_z,
                      float strength,
                      const IndexMask &node_mask);

/** Clay Thumb: to the closest point on `plane`, by the factor and `strength` (as `clay_thumb.cc`). */
bool mesh_clay_thumb_brush(const Depsgraph &depsgraph,
                           const Sculpt &sd,
                           Object &object,
                           const Brush &brush,
                           const float4 &plane,
                           float strength,
                           const IndexMask &node_mask);

/** Thumb: Draw Sharp's math (#mesh_draw_sharp_brush), with its own minimum dab size. */
bool mesh_thumb_brush(const Depsgraph &depsgraph,
                      const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float3 &offset,
                      const IndexMask &node_mask);

/** Rotate (Twist): the original positions turned about the sculpt normal around the brush's
 * location by `angle` times the factor (as `rotate.cc`). */
bool mesh_rotate_brush(const Depsgraph &depsgraph,
                       const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       float angle,
                       const IndexMask &node_mask);

/** Scrape Multiplane's brush pass (as `multiplane_scrape.cc`, #calc_faces): the two planes, the
 * side filter (`angle` >= 0), the plane trim. The dynamic mode's sample stays on the CPU. */
bool mesh_multiplane_scrape_brush(const Depsgraph &depsgraph,
                                  const Sculpt &sd,
                                  Object &object,
                                  const Brush &brush,
                                  const float4x4 &mat,
                                  const float4 &plane_0,
                                  const float4 &plane_1,
                                  float angle,
                                  float strength,
                                  const IndexMask &node_mask);

/** The Mask brush: the mask (the `.sculpt_mask` attribute's span) raised or lowered by the factor
 * and `strength`, clamped, and the nodes' fully masked / unmasked flags (as `mask.cc`). */
bool mesh_mask_brush(const Depsgraph &depsgraph,
                     const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     float strength,
                     MutableSpan<float> mask,
                     const IndexMask &node_mask);

/**
 * Draw Vector Displacement on a dense mesh (`draw_vector_displacement.cc`, #calc_faces): each vertex
 * moves by the brush texture's color (area plane mapping) times its brush factor, through
 * #calc_vertex_displacement. False: run the CPU path (radial symmetry passes, textures the GPU
 * can't sample exactly or other mappings, the dab's refusals, small dabs).
 */
bool mesh_vdm_brush(const Depsgraph &depsgraph,
                    const Sculpt &sd,
                    Object &object,
                    const Brush &brush,
                    const IndexMask &node_mask);

/**
 * Draw Face Sets on a dense mesh (`draw_face_sets.cc`, #calc_faces): per face of the dab's nodes, the
 * factor from its hide flag and mean mask, the brush falloff at its center, times `strength`;
 * `face_set_id` written into `face_sets` (by face) where it is over #face_set::FACE_SET_MIN_FADE.
 * False: run the CPU path (front face, auto-masking, textures, the dab's refusals, small dabs, the
 * switch `gpu_dense_nofacesets_`); a failed GPU run has written nothing or the same faces the CPU
 * writes, so the CPU path may run after it.
 */
bool mesh_face_set_brush(const Depsgraph &depsgraph,
                         const Sculpt &sd,
                         Object &object,
                         const Brush &brush,
                         float strength,
                         int face_set_id,
                         MutableSpan<int> face_sets,
                         const IndexMask &node_mask);

/**
 * The Enhance Details brush on a dense mesh (`enhance_details.cc`, #calc_faces): each vertex moves by
 * the stroke's detail direction (`detail_directions`, by vertex, made on the CPU at the stroke's first
 * dab) times its brush factor times `strength` (the clamped brush strength). False: run the CPU path
 * (the dab's refusals, the switch `gpu_dense_noenhance_`).
 */
bool mesh_enhance_details_brush(const Depsgraph &depsgraph,
                                const Sculpt &sd,
                                Object &object,
                                const Brush &brush,
                                float strength,
                                Span<float3> detail_directions,
                                const IndexMask &node_mask);

/**
 * Smooth Mask on a dense mesh (`smooth_mask.cc`, #do_smooth_brush_mesh): per iteration strength
 * (its #iteration_strengths), every vertex's neighbors' average mask from the masks before the
 * iteration, then the mask moved toward it by the brush factor times the strength, clamped; the
 * nodes' mask flags too. False: run the CPU path (brush textures, the dab's refusals, the switch
 * `gpu_dense_nosmoothmask_`).
 */
bool mesh_smooth_mask_brush(const Depsgraph &depsgraph,
                            const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            Span<float> strengths,
                            MutableSpan<float> mask,
                            const IndexMask &node_mask);

enum class MeshFilterKind {
  Inflate,
  Scale,
  Smooth,
  Sphere,
  Random,
  Sharpen,
  SurfaceSmooth,
  EnhanceDetails,
  Relax,
  RelaxFaceSets,
};

/**
 * One step of the Mesh Filter (`sculpt_filter_mesh.cc`: #calc_inflate_filter, #calc_scale_filter,
 * #calc_smooth_filter, #calc_sphere_filter, #calc_random_filter) over the filter's nodes, and
 * their bounds. Smooth moves every vertex from
 * the positions before the step (the CPU reads neighbors other threads are moving). False: run the
 * CPU path (auto-masking, some axes off, shape keys, deforming modifiers, mesh boundaries for
 * Smooth, small meshes, the switch). Sharpen (#calc_sharpen_filter) reads the filter cache's sharpen
 * factors and detail directions, made by #mesh_filter_sharpen_init on the CPU; also from the
 * positions before the step (off: `gpu_dense_nosharpen_`). Surface Smooth (#calc_surface_smooth_filter)
 * writes the cache's Laplacian displacements (off: `gpu_dense_nofiltersurf_`). Enhance Details
 * (#calc_enhance_details_filter) reads the cache's detail directions (off: `gpu_dense_noenhance_`).
 * Relax and Relax Face Sets (#calc_relax_filter, #calc_relax_face_sets_filter): not with mesh
 * boundaries in the nodes (off: `gpu_dense_nofilterrelax_`).
 */
bool mesh_filter(const Depsgraph &depsgraph,
                 Object &object,
                 MeshFilterKind kind,
                 float strength,
                 bool use_original_position,
                 const IndexMask &node_mask);

/**
 * Deferred completion (for pipelined strokes, off by default): with it on, a brush dab commits its
 * GPU work and returns before it is done. Until #mesh_gpu_wait, the dab's positions and its nodes'
 * bounds aren't current (the brush flushes the old bounds; the wait sets the new ones and flushes
 * them again), so whoever turns it on calls #mesh_gpu_wait before anything else reads them (the
 * stroke's "wait for the last dab"). Every call into this module waits first, so dabs never
 * overlap each other. Turning it off waits too.
 */
void mesh_set_deferred(bool deferred);
/**
 * A filter's iterations in one go (F6): between `true` and `false`, each #mesh_filter call
 * commits its GPU work behind the last one's and returns without waiting, so the iterations run
 * back to back on the GPU; `false` waits for the last and sets the nodes' bounds. In between,
 * nothing on the CPU may read the positions or the nodes' bounds (the filter's operator only
 * tags updates between iterations; a step the GPU declines waits first, #mesh_gpu_wait).
 */
void mesh_filter_batch(bool batch);
/** Waits for a deferred dab's GPU work and finishes it (nothing when there is none). */
void mesh_gpu_wait();

/**
 * Queued dabs on dense meshes (on by default; dev switch `gpu_dense_queue_off_` turns them off).
 * A dab of Draw, Inflate, Draw Sharp, Crease or Blob whose stroke has Accumulate off (its location
 * raycast, node search and area sample read original positions) is committed without waiting.
 * Until the queue drains, the positions moved and those nodes' bounds aren't current. Two things
 * the CPU reads mid-stroke can depend on queued work, because dense BVH nodes share their boundary
 * vertices: the undo copy of a newly touched node (its shared vertices are copied again on the GPU
 * in queue order, and land in the undo node when drained), and the raycast of the original
 * positions (#bke::pbvh::gpu_ray_wait drains if the ray meets such a node). Everything else that
 * reads positions drains first (#bke::pbvh::gpu_work_wait, and this call where multires calls
 * #grids_queue_drain).
 */
void mesh_queue_drain(bool positions_will_change);
/** Queued dense dabs not drained yet. */
bool mesh_queue_pending();

/** A stroke or a filter starts (its cache was just made): the module's per-stroke state (the
 * development switches, the undo copies) starts over. */
void mesh_stroke_begin();

/** Development (`gpu_dense_limit_bench_`): times the multires limit-surface evaluation at a stroke's
 * start into `sculpt_verify.log` (nothing otherwise). */
void debug_limit_bench(const Object &object);

struct MeshAreaParams {
  float3 location;
  float3 view_normal;
  float position_radius = 0.0f;
  float normal_radius = 0.0f;
  bool use_center = false;
  bool use_normal = false;
};

/** The sums of #AreaNormalCenterData: 0 for vertices facing the view, 1 for the others. */
struct MeshAreaSums {
  float3 area_cos[2];
  int count_co[2];
  float3 area_nos[2];
  int count_no[2];
};

/**
 * The brush's area sample on a dense mesh (#calc_area_normal_and_center_node_mesh for the nodes):
 * the original positions and normals where the stroke doesn't accumulate and the node has an undo
 * copy, the current ones otherwise; summed on the GPU. Sphere falloff only. False: sample on the
 * CPU.
 */
bool mesh_area_sums(const Depsgraph &depsgraph,
                    const Object &object,
                    const IndexMask &node_mask,
                    const MeshAreaParams &params,
                    MeshAreaSums &r_sums);

/** The brush of a fused plane dab (#mesh_plane_fused_dab). */
enum class MeshFusedKind : int8_t {
  /** `plane.cc`: Flatten, Fill, Scrape, Trim. */
  Plane = 0,
  ClayStrips = 1,
  Clay = 2,
};

/** What a fused plane dab's sample found (#calc_brush_plane's results). */
struct MeshFusedResult {
  float3 area_no = float3(0.0f);
  float3 area_co = float3(0.0f);
  /** The brush pass had a plane to work with. False: it moved nothing (take the usual path, with
   * the sample above). Always true for Clay. */
  bool valid = false;
};

/**
 * Fused plane dabs on dense meshes. A plane brush's dab (Clay, Clay Strips, the Plane brush) is an
 * area sample, a plane made from it, and the brush pass: on the GPU, two calls that each wait
 * (about 0.3 ms apiece, whatever the size). Fused, they are one submission: the sample, a kernel
 * that makes the plane and writes it into the brush pass's parameters, the brush pass, the bounds.
 *
 * The plane decides which nodes the Plane brush and Clay Strips reach, so their node search can't
 * know them: it takes the nodes the brush is expected to reach, a little more than the usual ones
 * (#mesh_plane_fused_margin), and leaves the plane to the brush pass (#mesh_plane_fused_defer).
 * After the GPU's work the caller finds the exact nodes from the plane, as the usual search does
 * (in `before_bounds`: the nodes still have the bounds from before the dab), runs the usual dab
 * on any the expected ones missed, and tags only the exact ones.
 *
 * Only for a stroke that accumulates (it samples the current surface), on its main symmetry pass,
 * with the area plane, a sphere falloff, no texture, no auto-masking and no plane stabilization
 * (the Plane brush's rolling average, which Trim uses); otherwise the two calls.
 * The dev switch `gpu_dense_fused_off_` turns it off.
 */

/** Whether this dab will be fused, asked at the node search: first without nodes (everything but
 * the dab's size), then with the nodes the brush is expected to reach. Clears a deferral left by
 * an earlier dab. */
bool mesh_plane_fused_wanted(const Sculpt &sd,
                             const Object &object,
                             const Brush &brush,
                             MeshFusedKind kind,
                             const IndexMask *brush_nodes);

/** The node search left this dab's plane to its brush pass; the brush pass asks (once). */
void mesh_plane_fused_defer(const Object &object);
bool mesh_plane_fused_take(const Object &object);

/** How much wider than the brush the expected nodes are searched (a part of the radius). */
float mesh_plane_fused_margin();

/**
 * The fused dab: the sample over `sample_nodes`, the plane, the brush over `brush_nodes`.
 * `displace` is the plane's move along its normal, `strength` the brush pass's (Clay Strips: the
 * stroke's), `height` and `depth` the Plane brush's. `before_bounds` runs after the GPU's work,
 * before the nodes get their new bounds; it must not call into this module. False: nothing ran,
 * take the usual path.
 */
bool mesh_plane_fused_dab(const Depsgraph &depsgraph,
                          const Sculpt &sd,
                          Object &object,
                          const Brush &brush,
                          MeshFusedKind kind,
                          const IndexMask &sample_nodes,
                          const IndexMask &brush_nodes,
                          float displace,
                          float strength,
                          float height,
                          float depth,
                          MeshFusedResult &r_result,
                          FunctionRef<void(const MeshFusedResult &)> before_bounds = {});

/** Counts a fused dab whose plane reached nodes outside the expected ones (the development log). */
void mesh_plane_fused_missed();

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT: sculpting on the GPU (see "Top priority: GPU sculpting" in `SHARiT_IOS_PLAN.md`).
 *
 * Brushes run as Metal compute kernels on the data Blender's CPU code uses: the iPad's CPU and
 * GPU share memory, so the multires grid arrays are wrapped as Metal buffers without a copy. Each
 * entry point returns false when it can't take the dab (a setting it doesn't handle yet, a dab
 * too small to be worth the GPU, no Metal, or the development switch
 * `Documents/gpu_sculpt_off_<n>` holding "on"); the brush then runs its CPU path as before.
 * Results match the CPU path within float rounding (checked by the GPU-vs-CPU checker).
 */

#pragma once

#include "BLI_array.hh"
#include "BLI_bit_vector.hh"
#include "BLI_bounds_types.hh"
#include "BLI_function_ref.hh"
#include "BLI_index_mask_fwd.hh"
#include "BLI_math_matrix_types.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_span.hh"
#include "BLI_vector.hh"

struct SubdivCCG;

namespace blender {
struct Depsgraph;
struct KelvinletParams;
struct Object;
struct Sculpt;
struct Brush;
struct SubdivCCGCoord;
}  // namespace blender

namespace blender::ed::sculpt_paint::pose {
struct IKChain;
}

namespace blender::ed::sculpt_paint::gpu_sculpt {

/**
 * At the start of each stroke step on a multires object (the first one too): notes the stroke, so
 * that wrapped arrays are checked once a stroke (#wrap). (A no-op GPU command here, to wake the
 * GPU before the step's work, made no measurable difference: the 0.3 to 0.6 ms from commit to GPU
 * start is the submission path and the GPU's clocks, not its waking up.)
 */
void grids_stroke_step(const Object &object);

/** The tiles a multires dab reaches, chosen as #sparse_tile_verts chooses them. */
struct GridsDabTiles {
  /** The nodes of the dab's node mask, in order. */
  Array<int> node_indices;
  /** Pairs: the grid, then the tile (x in the low 16 bits, y in the high). */
  Vector<uint32_t> tasks;
  /** For each node: the tiles the moves touch (as #apply_translations records them). */
  Array<BitVector<>> node_moved;
  /** Where each node's tiles start in #tasks (in tiles), and the end: nodes + 1 values. */
  Array<int64_t> node_first;
  /** For each node (when asked for): the vertices on grid edges in the reached tiles, as
   * node-local indices (grid in the node times the grid area, plus the offset in the grid). */
  Array<Vector<int>> node_edge_verts;
  /** Set by the caller before choosing the tiles: its kernels apply auto-masking's factors (a dab
   * with auto-masking is declined otherwise). */
  bool allow_automask = false;
  /** Likewise for the brush texture (#texture_params; the caller samples it, or ignores it where
   * its CPU path does). */
  bool allow_texture = false;
  /** Set by the caller: it can take a queued dab (#grids_queue_wanted). */
  bool allow_queue = false;
  /** Chosen: the dab goes to the queue. #tasks are then empty and #queue_grids lists the nodes'
   * grids: the GPU takes every tile of them and picks the reached ones from its own tile bounds,
   * by the sphere below. #node_moved is empty (the GPU records them). */
  bool queued = false;
  Vector<uint32_t> queue_grids;
  float3 reach_center = float3(0.0f);
  float reach_radius = 0.0f;
};

/**
 * Queued dabs (on by default; dev switch `gpu_dab_queue_off_` turns them off). A dab of a brush whose stroke works
 * from the original positions (Draw and Inflate with Accumulate off: their location raycast, node
 * search and area sample read the original positions, which the GPU never writes) is committed
 * without waiting. The GPU chooses the reached tiles from tile bounds it keeps current itself, and
 * records the moved tiles; #grids_queue_drain waits for the queue and gives the nodes their bounds
 * and moved tiles. Until then the grid positions, the nodes' bounds and the sculpt normal of a
 * queued Draw dab aren't current: whatever reads them drains first (#bke::pbvh::gpu_work_wait).
 */
bool grids_queue_wanted(const Object &object, const Brush &brush);
/**
 * Waits for the queued dabs and completes them (bounds, moved tiles, Draw's sculpt normal).
 * `positions_will_change`: something else is about to move vertices (a CPU dab, a restore), so
 * the GPU's copy of the tile bounds is dropped (made again from the nodes at the next queued dab).
 */
void grids_queue_drain(bool positions_will_change);
/** #grids_queue_drain when a queued Draw dab's sculpt normal is still on the GPU. */
void grids_queue_drain_normal();
/** A sculpt normal computed on the CPU supersedes a queued dab's (none to read back). */
void grids_queue_normal_superseded();
/** Queued dabs not drained yet (after a brush's GPU call: that dab was queued). */
bool grids_queue_pending();
/** Dev switch `gpu_undo_check_`: a stroke's end restores what its undo step stored (checks). */
bool grids_undo_check();
/**
 * The stroke's location raycast against the current grid positions on the GPU (dev switch
 * `gpu_raycast_`): the nearest hit's depth, nearer than `r_depth` (unchanged when none), as
 * #bke::pbvh::raycast with #node_raycast_grids finds it. False: the CPU raycasts.
 */
bool grids_raycast(Object &object,
                   const float3 &ray_start,
                   const float3 &ray_normal,
                   const IsectRayPrecalc &isect_precalc,
                   float &r_depth);

/**
 * Whether the GPU takes this multires dab (the brush settings, the dab's size, the switch), and
 * if so its tiles. Nothing changes yet: on false the brush runs its CPU path.
 */
bool grids_dab_tiles(const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const IndexMask &node_mask,
                     bool with_edge_verts,
                     GridsDabTiles &r_tiles);
/** As above, for a brush reaching the sphere at `center` (a strip's box, say). */
bool grids_dab_tiles(const Sculpt &sd,
                     Object &object,
                     const Brush &brush,
                     const IndexMask &node_mask,
                     const float3 &center,
                     float radius,
                     bool with_edge_verts,
                     GridsDabTiles &r_tiles);

/**
 * One Smooth iteration in the inner vertices of the tiles (not on a grid edge): each moves toward
 * the average of its four neighbors by its brush factor times `strength`, from the positions
 * before the iteration. False when Metal failed (nothing moved then).
 */
bool grids_smooth_inner(Object &object,
                        const Brush &brush,
                        const GridsDabTiles &tiles,
                        float strength);

/**
 * One Smooth iteration as #grids_smooth_inner, and in the same GPU submission the grid-edge band's
 * moves (`edge_moves` of the grid vertices `edge_verts`, computed on the CPU from the positions
 * before the iteration) and, with `finish`, the dab's finishing (#grids_dab_finish). False when
 * Metal failed (nothing moved then, the edge band neither).
 */
bool grids_smooth_iteration(Object &object,
                            const Brush &brush,
                            GridsDabTiles &tiles,
                            float strength,
                            Span<int> edge_verts,
                            Span<float3> edge_moves,
                            bool finish);

/** Whether #grids_smooth_dab is to be used (the dev switch `gpu_smooth_band_cpu_` says no: the
 * band on the CPU, an iteration a submission, a control). */
bool grids_smooth_band_on_gpu();

/**
 * Mask Filter Smooth on multires, one iteration (F6): the new mask of every grid vertex of the
 * filter's nodes into `new_masks` (the filter's node order: grid `slot_grids[i]` starts at
 * `slot_outs[i]`), as #smooth_mask_grids computes it from `subdiv_ccg.masks`. The caller applies
 * them as on the CPU path (#apply_new_mask_grids). False: the CPU path (hidden grid vertices, too
 * few vertices, the switches `gpu_sculpt_off_` and `gpu_mask_filter_cpu_`).
 */
bool grids_mask_smooth_step(const SubdivCCG &subdiv_ccg,
                            Span<int> slot_grids,
                            Span<int> slot_outs,
                            MutableSpan<float> new_masks);
/**
 * #grids_mask_smooth_step for the other neighbor mask filters (F6), each exact: `mode` 0 Smooth,
 * 1 Sharpen (#sharpen_mask_grids), 2 Grow (#grow_mask_grids), 3 Shrink (#shrink_mask_grids).
 */
bool grids_mask_filter_step(const SubdivCCG &subdiv_ccg,
                            Span<int> slot_grids,
                            Span<int> slot_outs,
                            MutableSpan<float> new_masks,
                            int mode);
/**
 * Mesh Filter Smooth on multires, one step (F6), with no auto-masking, all axes, no hidden grids,
 * no mesh boundaries and not from the original positions (the caller checks those): every vertex of
 * the grids `slot_grids` (the filter's nodes) toward the average of its neighbors, as
 * #calc_smooth_filter, all from the positions before the step (the CPU path reads neighbors other
 * threads are moving: stock Blender's race, so the two differ within rounding of that). False: the
 * CPU path (too few vertices, the switches `gpu_sculpt_off_` and `gpu_mesh_filter_cpu_`).
 */
bool grids_filter_smooth_step(SubdivCCG &subdiv_ccg, Span<int> slot_grids, float strength);
/**
 * Mesh Filter Relax on multires, one step (F6), on the same terms as #grids_filter_smooth_step
 * (the caller also checks there are no face-set filters: Relax, not Relax Face Sets), with the
 * normals up to date: every vertex of the grids `slot_grids` as #calc_relaxed_translations_grids,
 * from the positions before the step (the CPU path's race, as Smooth's). False: the CPU path.
 */
bool grids_filter_relax_step(SubdivCCG &subdiv_ccg, Span<int> slot_grids, float strength);
/**
 * Mesh Filter Sharpen on multires, one step (F6), on the same terms as #grids_filter_smooth_step
 * (no auto-masking, all axes, no hidden grids; the caller checks the first two): as
 * #calc_sharpen_filter with the filter's sharpen factors and detail directions, all from the
 * positions before the step (the CPU path's race again). False: the CPU path.
 */
bool grids_filter_sharpen_step(SubdivCCG &subdiv_ccg,
                               Span<int> slot_grids,
                               float strength,
                               Span<float> sharpen_factors,
                               Span<float3> detail_directions,
                               float smooth_ratio,
                               float intensify_detail_strength);
/**
 * Mesh Filter Surface Smooth on multires, one step (F6), on the same terms: both of
 * #calc_surface_smooth_filter's passes, the first from the positions before the step, the
 * laplacian displacements into `laplacian_disp` (the filter's). The original positions (per vertex
 * of `slot_grids`, as the nodes' undo data in node order) come from `gather_orig`, called at the
 * filter's first step (`first_step`) or when the grids change. False: the CPU path.
 */
bool grids_filter_surface_smooth_step(SubdivCCG &subdiv_ccg,
                                      Span<int> slot_grids,
                                      float strength,
                                      float shape_preservation,
                                      float current_vertex,
                                      MutableSpan<float3> laplacian_disp,
                                      bool first_step,
                                      FunctionRef<void(MutableSpan<float3>)> gather_orig);
/**
 * Sharpen's detail directions on multires (#calc_smooth_translations, at the filter's start): for
 * every vertex of the grids `slot_grids`, its neighbor average minus its position, into
 * `detail_directions` (per grid vertex). Exact: the same sums in the same order, read-only
 * positions. False: the CPU path.
 */
bool grids_detail_directions_step(const SubdivCCG &subdiv_ccg,
                                  Span<int> slot_grids,
                                  MutableSpan<float3> detail_directions);
/**
 * Mask Filter Increase / Decrease Contrast on multires (F6), all of a run's `iterations` at once:
 * a step is `gain * mask + offset` clamped to [0, 1] for each vertex by itself
 * (#mask_increase_contrast, #mask_decrease_contrast), so the steps are made back to back on the
 * GPU, exact. The masks after the last step go into `new_masks` as #grids_mask_smooth_step's; the
 * caller applies them once (a node changes over the run exactly when its masks differ at the end:
 * each mask only ever moves one way). False: the CPU path (hidden grid vertices, too few vertices,
 * the switches `gpu_sculpt_off_` and `gpu_mask_filter_cpu_`).
 */
bool grids_mask_contrast_steps(const SubdivCCG &subdiv_ccg,
                               Span<int> slot_grids,
                               Span<int> slot_outs,
                               MutableSpan<float> new_masks,
                               float gain,
                               float offset,
                               int iterations);
/**
 * Mesh Filter Erase Displacement on multires, one step (F6), with no auto-masking, all axes and no
 * hidden grids (the caller checks the first two): every vertex of the grids `slot_grids` toward
 * `limit_positions` (the filter's limit surface positions, per grid vertex), as
 * #calc_erase_displacement_filter. Exact: a vertex reads only its own data. False: the CPU path.
 */
bool grids_filter_erase_displacement_step(SubdivCCG &subdiv_ccg,
                                          Span<int> slot_grids,
                                          float strength,
                                          Span<float3> limit_positions);
/**
 * Mesh Filter Relax Face Sets on multires, one step (F6), on #grids_filter_relax_step's terms:
 * `relax_face_sets` false is the whole-mesh step (every third: vertices between face sets stay,
 * the others relax), true the face sets' step (only vertices between face sets move, toward their
 * neighbors between face sets), as #calc_relax_face_sets_filter, from the positions before the step
 * (the CPU path's race, as Relax's). `has_unique_face_set` is #face_set::vert_has_unique_face_set
 * for a grid vertex (called from several threads, for grid-edge vertices only); its answers are
 * kept while `face_sets_key` (a hash of the face sets) and the grids stay the same. False: the CPU
 * path.
 */
bool grids_filter_relax_face_sets_step(
    SubdivCCG &subdiv_ccg,
    Span<int> slot_grids,
    float strength,
    bool relax_face_sets,
    uint64_t face_sets_key,
    FunctionRef<bool(const SubdivCCGCoord &)> has_unique_face_set);
/** Self-checks on (`sculpt_verify_`): the filter also runs the CPU path and compares. */
bool grids_mask_smooth_verify();
/** Logs how many of the GPU's new masks differ from the CPU's (`sculpt_verify.log`). */
void grids_mask_smooth_compare(Span<float> gpu, Span<float> cpu, const char *name = "smooth");
/** A number that changes with every stroke (and within its first step): for what is kept for a
 * stroke outside this module. */
uint64_t grids_stroke_generation();
/**
 * A whole Smooth dab in one GPU submission: for each of `strengths`, the grid-edge band's moves
 * (the grid vertices `band_verts`, each moved toward the average of its neighbors
 * `band_neighbors[band_first[i] .. band_first[i + 1]]`, grid vertices in the order the CPU averages
 * them; none: it stays), the inner vertices' (#grids_smooth_inner), all from the positions before
 * the iteration, applied; then the dab's finishing. False when Metal refused (nothing moved).
 */
bool grids_smooth_dab(Object &object,
                      const Brush &brush,
                      GridsDabTiles &tiles,
                      Span<float> strengths,
                      Span<int> band_verts,
                      Span<uint32_t> band_first,
                      Span<uint32_t> band_neighbors);

/** After a dab's moves: the moved tiles recorded and their bounds and the node bounds made (the
 * bounds on the GPU). */
void grids_dab_finish(Object &object, GridsDabTiles &tiles);

/**
 * A brush that moves each vertex by `offset` times its factor (Draw) on multires grids: the
 * factor from the mask, front faces, the distance to the brush, hardness and the falloff curve,
 * as #calc_factors_common_grids computes it. Positions, the node bounds and the moved tiles are
 * updated as the CPU path does. False: run the CPU path.
 */
bool grids_offset_brush(const Depsgraph &depsgraph,
                        const Sculpt &sd,
                        Object &object,
                        const Brush &brush,
                        const float3 &offset,
                        const IndexMask &node_mask);

/**
 * Grab on multires grids: each vertex moves by `offset` times its factor, the factor measured at
 * the vertex's original position (the stroke's undo copy), with silhouette, as `grab.cc` does.
 * False: run the CPU path.
 */
bool grids_grab_brush(const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float3 &offset,
                      const IndexMask &node_mask);

/**
 * Layer on multires grids (no persistent base): the factor measured at the original positions,
 * each vertex's displacement factor in `displacement` (indexed as the grids' positions) raised and
 * clamped, the vertex moved toward its original position raised along the original normal, as
 * `layer.cc` does. False: run the CPU path.
 */
bool grids_layer_brush(const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       MutableSpan<float> displacement,
                       const IndexMask &node_mask);

/** Elastic Deform on multires grids: the Kelvinlet move (any of its types) of each vertex's original
 * position, every tile of the nodes, by its mask factor, as `elastic_deform.cc` computes it. False:
 * run the CPU path. */
bool grids_elastic_deform_brush(const Sculpt &sd,
                                Object &object,
                                const Brush &brush,
                                const KelvinletParams &kelvinlet,
                                const float3 &grab_delta,
                                const IndexMask &node_mask);

/** The Mask brush on multires grids (`mask.cc`, #calc_grids): each reached vertex's mask moved
 * toward 1 (strength > 0) or 0 by its factor, clamped, as the CPU does; masks only (the caller
 * updates the nodes' mask flags). Dev switch `gpu_mask_brush_grids_off_` "on": the CPU. False: run
 * the CPU path (nothing changed). */
bool grids_mask_brush(const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      float strength,
                      const IndexMask &node_mask);

/** Mesh Filter Sphere on multires, one step, on #grids_filter_erase_displacement_step's terms (no
 * auto-masking, all axes, no hidden grids; the caller checks the first two): every vertex of the
 * grids `slot_grids` as #calc_sphere_filter. Exact: a vertex reads only its own data. Dev switch
 * `gpu_filter_sphere_grids_off_` (and the filters' `gpu_mesh_filter_cpu_`) "on": the CPU. False: the
 * CPU path. */
bool grids_filter_sphere_step(SubdivCCG &subdiv_ccg, Span<int> slot_grids, float strength);

/** The Relax Face Sets brush on multires grids (`relax.cc`, #do_relax_face_sets_brush_grids), one
 * call (one iteration strength): each reached vertex's factor (with the face-set filter) and
 * relaxed translation from the current positions, then all applied, as the CPU does (it, too,
 * makes every translation before applying any: exact). `vert_flags` gives a grid-edge vertex's flags
 * (bit 0 mesh boundary, bit 1 one face set around it); its answers are kept while `flags_key` (the
 * caller's hash of the face sets and boundaries) and the grids stay. Dev switch
 * `gpu_relax_fs_brush_grids_off_` "on": the CPU. False: run the CPU path (nothing changed). */
bool grids_relax_face_sets_brush(const Sculpt &sd,
                                 Object &object,
                                 const Brush &brush,
                                 float strength,
                                 bool relax_face_sets,
                                 uint64_t flags_key,
                                 FunctionRef<uint8_t(const SubdivCCGCoord &)> vert_flags,
                                 const IndexMask &node_mask);

/** Mesh Filter Inflate (`mode` 0), Scale (1) and Random (2) on multires, one step, on
 * #grids_filter_sphere_step's terms: every vertex of the nodes as #calc_inflate_filter,
 * #calc_scale_filter, #calc_random_filter, from each node's undo copy (its original normals or
 * positions), wrapped as Metal buffers without copying and kept for the filter (`filter_key`).
 * Exact: a vertex reads only its own data. Dev switch `gpu_filter_orig_grids_off_` (and the
 * filters' `gpu_mesh_filter_cpu_`) "on": the CPU. False: the CPU path (nothing moved). */
bool grids_filter_orig_step(const Object &object,
                            const IndexMask &node_mask,
                            int mode,
                            float strength,
                            int seed,
                            const void *filter_key);

/** Surface Smooth on multires grids (`surface_smooth.cc`, #do_surface_smooth_brush_grids): the
 * factors once, then each iteration's Laplacian and displace steps over every vertex of the
 * nodes, as the CPU does, but every neighbor read from before the step (the CPU's node threads
 * read positions other nodes are moving: stock Blender's race at the nodes' borders); the
 * Laplacian displacements into `laplacian_disp` (the stroke's). Dev switch
 * `gpu_surface_smooth_grids_off_` "on": the CPU. False: run the CPU path (nothing changed). */
bool grids_surface_smooth_brush(const Sculpt &sd,
                                Object &object,
                                const Brush &brush,
                                MutableSpan<float3> laplacian_disp,
                                const IndexMask &node_mask);

/** Smear Multires Displacement on multires grids (`multires_displacement_smear.cc`, #calc_node):
 * each reached vertex toward its limit position plus its neighbors' weighted previous displacement
 * by its factor times `strength`, as the CPU does (`limit` and `prev_displacement` by grid vertex,
 * the caller's; the previous displacement stored for the dab's nodes first). Drag, Pinch and
 * Expand. Dev switch `gpu_smear_displacement_grids_off_` "on": the CPU. False: run the CPU path
 * (nothing changed). */
bool grids_smear_displacement_brush(const Sculpt &sd,
                                    Object &object,
                                    const Brush &brush,
                                    float strength,
                                    Span<float3> limit,
                                    Span<float3> prev_displacement,
                                    const IndexMask &node_mask);

/** Erase Multires Displacement on multires grids (`multires_displacement_eraser.cc`, #calc_node):
 * each reached vertex toward its limit surface position by its factor times `strength`, as the
 * CPU does, the limit positions from the cache (#BKE_subdiv_ccg_limit_positions_begin, filled here
 * for the dab's grids). Dev switch `gpu_erase_displacement_grids_off_` "on": the CPU; also the CPU
 * when the cache is off. False: run the CPU path (nothing changed). */
bool grids_erase_displacement_brush(const Sculpt &sd,
                                    Object &object,
                                    const Brush &brush,
                                    float strength,
                                    const IndexMask &node_mask);

/** The Smooth Mask brush on multires grids (`smooth_mask.cc`, #calc_grids): for each of
 * `iteration_strengths`, each reached vertex's mask toward the average of its neighbors' by its
 * factor, clamped, as the CPU does, but every neighbor read from the masks before the iteration
 * (the CPU's node threads read neighbors other nodes are writing: stock Blender's race at the
 * nodes' borders); masks only (the caller updates the nodes' mask flags). Dev switch
 * `gpu_smooth_mask_grids_off_` "on": the CPU. False: run the CPU path (nothing changed). */
bool grids_smooth_mask_brush(const Sculpt &sd,
                             Object &object,
                             const Brush &brush,
                             Span<float> iteration_strengths,
                             const IndexMask &node_mask);

/** Draw Face Sets on multires grids (`draw_face_sets.cc`, #calc_grids): the base face of each
 * reached vertex whose factor times `strength` is over #FACE_SET_MIN_FADE gets `face_set_id`
 * (`face_sets`: the mesh's face set attribute), as the CPU does. Dev switch
 * `gpu_face_set_brush_grids_off_` "on": the CPU. False: run the CPU path (nothing changed). */
bool grids_face_set_brush(const Sculpt &sd,
                          Object &object,
                          const Brush &brush,
                          float strength,
                          int face_set_id,
                          MutableSpan<int> face_sets,
                          const IndexMask &node_mask);

/** Pose on multires grids (`sculpt_pose.cc`, #calc_grids): each vertex at its original position
 * plus the IK chain's translation (#POSE_GPU_MSL, `sculpt_gpu_pose.hh`) times its factor, every
 * tile of the nodes, bit for bit the CPU's. Geometry deform target only; at most
 * #POSE_GPU_MAX_SEGMENTS segments. Dev switch `gpu_pose_grids_off_` "on": the CPU. False: run the
 * CPU path. */
bool grids_pose_brush(const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const pose::IKChain &chain,
                      const IndexMask &node_mask);

/** Rotate on multires grids: each vertex's original position turned around the brush's location
 * about the sculpt normal by `angle` times its factor (measured at the original positions), as
 * `rotate.cc` does. False: run the CPU path. */
bool grids_rotate_brush(const Sculpt &sd,
                        Object &object,
                        const Brush &brush,
                        float angle,
                        const IndexMask &node_mask);

/** Draw Sharp (and Thumb) on multires grids: Grab's measure (the original positions), Draw's
 * offset. */
bool grids_draw_sharp_brush(const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            const float3 &offset,
                            const IndexMask &node_mask);

/** Inflate on multires grids: each vertex moves along its normal, scaled by `scale` per axis,
 * by its factor (as `inflate.cc`). False: run the CPU path. */
bool grids_inflate_brush(const Sculpt &sd,
                         Object &object,
                         const Brush &brush,
                         const float3 &scale,
                         const IndexMask &node_mask);

/** Crease and Blob on multires grids: toward the brush's center by the factor and `strength`,
 * kept in the plane of the sculpt normal, plus `offset` by the factor (as `crease.cc`). False: run
 * the CPU path. */
bool grids_crease_brush(const Sculpt &sd,
                        Object &object,
                        const Brush &brush,
                        const float3 &offset,
                        float strength,
                        const IndexMask &node_mask);

/** The CPU's share of a dab: for each node of the tiles, the translations of its vertices on grid
 * edges (#GridsDabTiles::node_edge_verts, in order), from the positions before the dab. */
using GridsEdgeTranslations =
    FunctionRef<void(const GridsDabTiles &tiles, MutableSpan<Vector<float3>> r_translations)>;

/**
 * Relax Slide's slide on multires grids (not with front faces): the factor measured at the
 * original positions, each vertex pulled along the slide's direction by its neighbors, as
 * `topology_slide.cc` does, but every vertex reading the positions from before the dab (the CPU
 * reads neighbors other threads are moving). The vertices on grid edges get `edge_translations`.
 * False: run the CPU path.
 */
bool grids_topology_slide_brush(const Sculpt &sd,
                                Object &object,
                                const Brush &brush,
                                const IndexMask &node_mask,
                                GridsEdgeTranslations edge_translations);

/** Snake Hook on multires grids (not the elastic mode): `grab_delta` by the factor and strength,
 * the pinch and the rake rotation, as `snake_hook.cc` computes them. False: run the CPU path. */
bool grids_snake_hook_brush(const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            const float3 &grab_delta,
                            const IndexMask &node_mask);

/** Pinch/Magnify on multires grids: toward the brush's center along the stroke's x and z axes,
 * by the factor and strength (as `pinch.cc`). False: run the CPU path. */
bool grids_pinch_brush(const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float3 &stroke_x,
                       const float3 &stroke_z,
                       const IndexMask &node_mask);

/** Clay Thumb on multires grids: each vertex moves to its closest point on `plane` by its factor
 * and `strength` (as `clay_thumb.cc`). False: run the CPU path. */
bool grids_clay_thumb_brush(const Sculpt &sd,
                            Object &object,
                            const Brush &brush,
                            const float4 &plane,
                            float strength,
                            const IndexMask &node_mask);

/** #ScrapeSampleData in `multiplane_scrape.cc`: the two sides of the stroke. */
struct GridsMultiplaneSample {
  float3 area_cos[2];
  float3 area_nos[2];
  int area_count[2];
};

/** Multiplane Scrape's dynamic-mode sample on multires grids (#sample_surface): the positions and
 * the weighted normals on each side of the stroke, summed on the GPU. False: sample on the CPU. */
bool grids_multiplane_sample(const Sculpt &sd,
                             Object &object,
                             const Brush &brush,
                             const float4x4 &mat,
                             const IndexMask &node_mask,
                             GridsMultiplaneSample &r_sample);

/** Multiplane Scrape on multires grids (the brush pass; a dynamic mode's sampling stays on the
 * CPU): `mat` the brush's space, the planes of the two sides, the scrape angle (negative: no side
 * filter), as `multiplane_scrape.cc` computes it. False: run the CPU path. */
bool grids_multiplane_scrape_brush(const Sculpt &sd,
                                   Object &object,
                                   const Brush &brush,
                                   const float4x4 &mat,
                                   const float4 &plane_0,
                                   const float4 &plane_1,
                                   float angle,
                                   float strength,
                                   const IndexMask &node_mask);

/** Clay on multires grids: each vertex moves toward `plane` by `strength` and its factor (as
 * `clay.cc`). False: run the CPU path. */
bool grids_clay_brush(const Sculpt &sd,
                      Object &object,
                      const Brush &brush,
                      const float4 &plane,
                      float strength,
                      const IndexMask &node_mask);

/** The Plane brush (Flatten, Fill and others) on multires grids, as `plane.cc` computes it.
 * False: run the CPU path. */
bool grids_plane_brush(const Sculpt &sd,
                       Object &object,
                       const Brush &brush,
                       const float4x4 &mat,
                       const float3 &plane_normal,
                       float strength,
                       float height,
                       float depth,
                       const IndexMask &node_mask);

/**
 * Clay Strips on multires grids: each vertex moves by `offset` times its factor, from its
 * position in the strip's space (`mat`, as #calc_local_positions uses it): the mask, front faces,
 * the height above the plane, plane trim, the square distance with the tip's roundness, hardness
 * and the falloff curve, as `clay_strips.cc` computes it. False: run the CPU path.
 */
bool grids_clay_strips_brush(const Sculpt &sd,
                             Object &object,
                             const Brush &brush,
                             const float4x4 &mat,
                             const float3 &offset,
                             const IndexMask &node_mask);

/** One node's data for the brush's area sample (#calc_area_normal_and_center). */
struct GridsAreaSource {
  Span<float3> positions;
  Span<float3> normals;
  /** Bounds of the tiles of the same positions (#GridsNode::tile_bounds_ or the original's). */
  Span<Bounds<float3>> tile_bounds;
  Span<int> grids;
  /** The arrays are the node's own (the original positions, in node order), not the grids'. */
  bool node_local = false;
  /** The node's bounds of the same positions (the union of `tile_bounds`): a node wholly inside
   * the sample's reach takes all its tiles untested. Empty (min > max): test every tile. */
  Bounds<float3> node_bounds = {float3(1.0f), float3(-1.0f)};
};

struct GridsAreaParams {
  float3 location;
  float3 view_normal;
  float position_radius = 0.0f;
  float normal_radius = 0.0f;
  bool use_center = false;
  bool use_normal = false;
};

/** The sums of #AreaNormalCenterData: 0 for vertices facing the view, 1 for the others. */
struct GridsAreaSums {
  float3 area_cos[2];
  int count_co[2];
  float3 area_nos[2];
  int count_no[2];
};

/**
 * The brush's area sample on multires grids: the weighted positions and normals of the vertices
 * within the radii, summed on the GPU. False when the GPU doesn't take it (too few tiles, the
 * switch, no Metal): sample on the CPU then.
 */
bool grids_area_sums(const Object &object,
                     Span<GridsAreaSource> sources,
                     const GridsAreaParams &params,
                     GridsAreaSums &r_sums);

/**
 * Draw on multires with its area sample in the same GPU submission. #update_sculpt_normal calls
 * this instead of sampling: when both the sample (`sources`, `params`) and the brush's tiles can go
 * to the GPU, the sculpt normal is left to the dab's brush pass (#grids_draw_deferred) and true is
 * returned. The normal is then unset until that pass, so a brush that doesn't take it must call
 * #resolve_deferred_sculpt_normal first (`draw.cc`).
 */
bool grids_defer_sculpt_normal(const Sculpt &sd,
                               Object &object,
                               const Brush &brush,
                               const IndexMask &node_mask,
                               Span<GridsAreaSource> sources,
                               const GridsAreaParams &params);
/** Whether this object's current dab has its sculpt normal left to the GPU. */
bool grids_sculpt_normal_deferred(const Object &object);
/** Forgets a deferred sculpt normal (the CPU computes it after all). */
void grids_cancel_deferred_normal();
/**
 * Draw's dab with the deferred area sample, in one GPU submission: the sample, the sculpt normal
 * and Draw's offset from it (#tilt_effective_normal_get), the brush, the bounds. Sets the stroke's
 * sculpt normal as #update_sculpt_normal would. False: nothing moved, and the normal is still to
 * be computed (on the CPU).
 */
bool grids_draw_deferred(Object &object, const Brush &brush);

/**
 * Clay Strips on multires with its plane made on the GPU, in the brush's submission: the area
 * sample (`sources`, `params`), the plane (tilt, displacement `displace`), the strip space, its
 * offset and the box's bounding sphere, then the tile cull, the brush and the moved tiles'
 * bounds (the queue's passes), one wait. #node_mask is every node the strip could reach. True:
 * left to #grids_clay_strips_deferred.
 */
bool grids_defer_clay_strips_plane(const Sculpt &sd,
                                   Object &object,
                                   const Brush &brush,
                                   const IndexMask &node_mask,
                                   const IndexMask &undo_mask,
                                   Span<GridsAreaSource> sources,
                                   const GridsAreaParams &params,
                                   float displace);
/** Forgets a deferred Clay Strips plane. */
void grids_cancel_deferred_strips();
/** Development (`gpu_grids_log_`): the grids' positions and normals as hashes in the log. */
void dev_log_grids(const SubdivCCG &subdiv_ccg, const char *what);
enum class StripsDab {
  /** Nothing moved, nothing known: the plane and the dab are left to the CPU. */
  Declined,
  /** The dab is done; the stroke's sculpt normal and last center are set as #calc_brush_plane
   * and #update_sculpt_normal do. */
  Done,
  /** The plane is made (the sculpt normal and last center set), but the strip reaches a node
   * outside `undo_mask`: nothing moved. The caller pushes undo for the reach nodes and does the
   * dab with the plane. */
  Refused,
};
/**
 * The deferred Clay Strips dab. `undo_mask` of #grids_defer_clay_strips_plane: the nodes undo was
 * pushed for (within `node_mask`); the GPU moves nothing when it reaches a tile of another node.
 * `r_reach_nodes`: the deferral's `node_mask`.
 */
StripsDab grids_clay_strips_deferred(Object &object,
                                     const Brush &brush,
                                     Vector<int> &r_reach_nodes,
                                     float3 &r_plane_normal,
                                     float3 &r_plane_center);

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

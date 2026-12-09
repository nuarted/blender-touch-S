/* SPDX-FileCopyrightText: 2018 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup bke
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include "BKE_subdiv_ccg.hh"
#include "BKE_sculpt_timing.hh"

#include <mutex>
#include <optional>

#include "MEM_guardedalloc.h"

#include "BLI_array.hh"
#include "BLI_enumerable_thread_specific.hh"
#include "BLI_bit_span.hh"
#include "BLI_index_mask.hh"
#include "BLI_map.hh"
#include "BLI_math_bits.hh"
#include "BLI_math_geom_c.hh"
#include "BLI_math_vector.hh"
#include "BLI_math_vector_c.hh"
#include "BLI_ordered_edge.hh"
#include "BLI_set.hh"
#include "BLI_task.hh"
#include "BLI_vector_set.hh"

#include "BKE_ccg.hh"
#include "BKE_mesh.hh"
#include "BKE_subdiv.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_subdiv_eval.hh"

#ifdef WITH_OPENSUBDIV
#  include "opensubdiv_topology_refiner.hh"
#endif

namespace blender {

SubdivCCGTileNormalsFn subdiv_ccg_gpu_tile_normals = nullptr;

using namespace bke::subdiv;
using namespace bke::ccg;

/* -------------------------------------------------------------------- */
/** \name Various forward declarations
 * \{ */

#ifdef WITH_OPENSUBDIV

static void subdiv_ccg_average_inner_face_grids(SubdivCCG &subdiv_ccg,
                                                const CCGKey &key,
                                                const IndexRange face);

void subdiv_ccg_average_faces_boundaries_and_corners(SubdivCCG &subdiv_ccg,
                                                     const CCGKey &key,
                                                     const IndexMask &face_mask);

/** \} */

/* -------------------------------------------------------------------- */
/** \name Internal helpers for CCG creation
 * \{ */

/* TODO(sergey): Make it more accessible function. */
static int topology_refiner_count_face_corners(
    const opensubdiv::TopologyRefinerImpl *topology_refiner)
{
  const int num_faces = topology_refiner->base_level().GetNumFaces();
  int num_corners = 0;
  for (int face_index = 0; face_index < num_faces; face_index++) {
    num_corners += topology_refiner->base_level().GetFaceVertices(face_index).size();
  }
  return num_corners;
}

/* NOTE: Grid size and layer flags are to be filled in before calling this
 * function. */
static void subdiv_ccg_alloc_elements(SubdivCCG &subdiv_ccg,
                                      Subdiv &subdiv,
                                      const SubdivToCCGSettings &settings)
{
  const opensubdiv::TopologyRefinerImpl *topology_refiner = subdiv.topology_refiner;
  /* Allocate memory for surface grids. */
  const int64_t num_grids = topology_refiner_count_face_corners(topology_refiner);
  const int64_t grid_size = grid_size_from_level(subdiv_ccg.level);
  const int64_t grid_area = grid_size * grid_size;
  subdiv_ccg.positions.reinitialize(num_grids * grid_area);
  if (settings.need_normal) {
    subdiv_ccg.normals.reinitialize(num_grids * grid_area);
  }
  if (settings.need_mask) {
    subdiv_ccg.masks.reinitialize(num_grids * grid_area);
  }
  /* TODO(sergey): Allocate memory for loose elements. */
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Grids evaluation
 * \{ */

static void subdiv_ccg_eval_grid_element_mask(SubdivCCG &subdiv_ccg,
                                              SubdivCCGMaskEvaluator *mask_evaluator,
                                              const int ptex_face_index,
                                              const float u,
                                              const float v,
                                              const int element)
{
  if (subdiv_ccg.masks.is_empty()) {
    return;
  }
  if (mask_evaluator != nullptr) {
    subdiv_ccg.masks[element] = mask_evaluator->eval_mask(mask_evaluator, ptex_face_index, u, v);
  }
  else {
    subdiv_ccg.masks[element] = 0.0f;
  }
}

/** The limit surface location of a grid element (`x`, `y` in grid `corner` of a face). */
static PatchPoint grid_element_patch_point(const SubdivCCG &subdiv_ccg,
                                           const Span<int> face_ptex_offset,
                                           const int face_index,
                                           const int corner,
                                           const int x,
                                           const int y)
{
  const float grid_size_1_inv = 1.0f / (subdiv_ccg.grid_size - 1);
  if (subdiv_ccg.faces[face_index].size() == 4) {
    /* A quad is one ptex face; its grids are its rotated quarters. */
    float u, v;
    rotate_grid_to_quad(corner, x * grid_size_1_inv, y * grid_size_1_inv, &u, &v);
    return {face_ptex_offset[face_index], u, v};
  }
  /* Other faces have a ptex face a corner. */
  return {face_ptex_offset[face_index] + corner,
          1.0f - (y * grid_size_1_inv),
          1.0f - (x * grid_size_1_inv)};
}

/**
 * Every grid element's limit position (with displacement) and normal, in batches of
 * #EVAL_BATCH_POINTS consecutive elements (grids are stored one after the other): their limit
 * points are evaluated together (on the GPU where possible), then each element is finished on
 * its own, in parallel. Each element gets what it got one at a time before.
 */
static bool subdiv_ccg_evaluate_grids(SubdivCCG &subdiv_ccg,
                                      Subdiv &subdiv,
                                      SubdivCCGMaskEvaluator *mask_evaluator)
{
  const Span<int> face_ptex_offset = face_ptex_offset_get(&subdiv);
  BLI_assert(face_ptex_offset.size() == subdiv_ccg.faces.size() + 1);
  const int grid_size = subdiv_ccg.grid_size;
  const int grid_area = subdiv_ccg.grid_area;
  const bool use_displacement = subdiv.displacement_evaluator != nullptr;
  const bool use_normals = !subdiv_ccg.normals.is_empty();
  const int64_t elements_num = int64_t(subdiv_ccg.grids_num) * grid_area;

  Array<PatchPoint> points(std::min<int64_t>(elements_num, EVAL_BATCH_POINTS));
  Array<float3> P(points.size()), dPdu(points.size()), dPdv(points.size());
  for (int64_t start = 0; start < elements_num; start += EVAL_BATCH_POINTS) {
    const IndexRange batch(start, std::min<int64_t>(EVAL_BATCH_POINTS, elements_num - start));
    threading::parallel_for(IndexRange(batch.size()), 4096, [&](const IndexRange range) {
      for (const int64_t i : range) {
        const int64_t element = batch.start() + i;
        const int grid = int(element / grid_area);
        const int offset = int(element % grid_area);
        const int face_index = subdiv_ccg.grid_to_face_map[grid];
        const int corner = grid - int(subdiv_ccg.faces[face_index].start());
        points[i] = grid_element_patch_point(
            subdiv_ccg, face_ptex_offset, face_index, corner, offset % grid_size, offset / grid_size);
      }
    });
    const IndexRange batch_points = IndexRange(batch.size());
    /* Displacement and normals use the derivatives (#eval_final_point,
     * #eval_limit_point_and_normal); only plain positions skip the degenerate case. */
    eval_limit_points_and_derivatives(&subdiv,
                                      points.as_span().slice(batch_points),
                                      use_displacement || use_normals,
                                      P.as_mutable_span().slice(batch_points),
                                      dPdu.as_mutable_span().slice(batch_points),
                                      dPdv.as_mutable_span().slice(batch_points));
    threading::parallel_for(batch_points, 4096, [&](const IndexRange range) {
      for (const int64_t i : range) {
        const int element = int(batch.start() + i);
        const PatchPoint &point = points[i];
        if (use_displacement) {
          float3 D;
          eval_displacement(&subdiv, point.ptex_face, point.u, point.v, dPdu[i], dPdv[i], D);
          subdiv_ccg.positions[element] = P[i] + D;
        }
        else if (use_normals) {
          subdiv_ccg.positions[element] = P[i];
          subdiv_ccg.normals[element] = math::normalize(math::cross(dPdu[i], dPdv[i]));
        }
        else {
          subdiv_ccg.positions[element] = P[i];
        }
        subdiv_ccg_eval_grid_element_mask(
            subdiv_ccg, mask_evaluator, point.ptex_face, point.u, point.v, element);
      }
    });
  }
  /* If displacement is used, need to calculate normals after all final
   * coordinates are known. */
  if (use_displacement) {
    BKE_subdiv_ccg_recalc_normals(subdiv_ccg);
  }
  return true;
}

static void subdiv_ccg_allocate_adjacent_edges(SubdivCCG &subdiv_ccg, const int num_edges)
{
  subdiv_ccg.adjacent_edges = Array<SubdivCCGAdjacentEdge>(num_edges, SubdivCCGAdjacentEdge{});
}

static SubdivCCGCoord subdiv_ccg_coord(int grid_index, int x, int y)
{
  SubdivCCGCoord coord{};
  coord.grid_index = grid_index;
  coord.x = x;
  coord.y = y;
  return coord;
}

/* Returns storage where boundary elements are to be stored. */
static MutableSpan<SubdivCCGCoord> subdiv_ccg_adjacent_edge_add_face(
    const int num_elements, SubdivCCGAdjacentEdge &adjacent_edge)
{
  Array<SubdivCCGCoord> coords(num_elements);
  adjacent_edge.boundary_coords.append(std::move(coords));
  return adjacent_edge.boundary_coords[adjacent_edge.boundary_coords.size() - 1];
}

static void subdiv_ccg_init_faces_edge_neighborhood(SubdivCCG &subdiv_ccg)
{
  Subdiv *subdiv = subdiv_ccg.subdiv;
  const OffsetIndices<int> faces = subdiv_ccg.faces;
  const OpenSubdiv::Far::TopologyLevel &base_level = subdiv->topology_refiner->base_level();
  const int num_edges = base_level.GetNumEdges();
  const int grid_size = subdiv_ccg.grid_size;
  if (num_edges == 0) {
    /* Early output, nothing to do in this case. */
    return;
  }
  subdiv_ccg_allocate_adjacent_edges(subdiv_ccg, num_edges);

  /* Store adjacency for all faces. */
  for (const int face_index : faces.index_range()) {
    const IndexRange face = faces[face_index];
    const int num_face_grids = face.size();
    const OpenSubdiv::Far::ConstIndexArray face_vertices = base_level.GetFaceVertices(face_index);
    /* Note that order of edges is same as order of MLoops, which also
     * means it's the same as order of grids. */
    const OpenSubdiv::Far::ConstIndexArray face_edges = base_level.GetFaceEdges(face_index);
    /* Store grids adjacency for this edge. */
    for (int corner = 0; corner < num_face_grids; corner++) {
      const int vertex_index = face_vertices[corner];
      const int edge_index = face_edges[corner];
      const OpenSubdiv::Far::ConstIndexArray edge_vertices = base_level.GetEdgeVertices(
          edge_index);
      const bool is_edge_flipped = (edge_vertices[0] != vertex_index);
      /* Grid which is adjacent to the current corner. */
      const int current_grid_index = face.start() + corner;
      /* Grid which is adjacent to the next corner. */
      const int next_grid_index = face.start() + (corner + 1) % num_face_grids;
      /* Add new face to the adjacent edge. */
      SubdivCCGAdjacentEdge &adjacent_edge = subdiv_ccg.adjacent_edges[edge_index];
      MutableSpan<SubdivCCGCoord> boundary_coords = subdiv_ccg_adjacent_edge_add_face(
          grid_size * 2, adjacent_edge);
      /* Fill CCG elements along the edge. */
      int boundary_element_index = 0;
      if (is_edge_flipped) {
        for (int i = 0; i < grid_size; i++) {
          boundary_coords[boundary_element_index++] = subdiv_ccg_coord(
              next_grid_index, grid_size - i - 1, grid_size - 1);
        }
        for (int i = 0; i < grid_size; i++) {
          boundary_coords[boundary_element_index++] = subdiv_ccg_coord(
              current_grid_index, grid_size - 1, i);
        }
      }
      else {
        for (int i = 0; i < grid_size; i++) {
          boundary_coords[boundary_element_index++] = subdiv_ccg_coord(
              current_grid_index, grid_size - 1, grid_size - i - 1);
        }
        for (int i = 0; i < grid_size; i++) {
          boundary_coords[boundary_element_index++] = subdiv_ccg_coord(
              next_grid_index, i, grid_size - 1);
        }
      }
    }
  }
}

static void subdiv_ccg_allocate_adjacent_vertices(SubdivCCG &subdiv_ccg, const int num_vertices)
{
  subdiv_ccg.adjacent_verts = Array<SubdivCCGAdjacentVertex>(num_vertices,
                                                             SubdivCCGAdjacentVertex{});
}

/* Returns storage where corner elements are to be stored. This is a pointer
 * to the actual storage. */
static void subdiv_ccg_adjacent_vertex_add_face(SubdivCCGAdjacentVertex &adjacent_vertex,
                                                const int grid_index,
                                                const short x,
                                                const short y)
{
  adjacent_vertex.corner_coords.append(SubdivCCGCoord{grid_index, x, y});
}

static void subdiv_ccg_init_faces_vertex_neighborhood(SubdivCCG &subdiv_ccg)
{
  Subdiv *subdiv = subdiv_ccg.subdiv;
  const OffsetIndices<int> faces = subdiv_ccg.faces;
  const opensubdiv::TopologyRefinerImpl *topology_refiner = subdiv->topology_refiner;
  const int num_vertices = topology_refiner->base_level().GetNumVertices();
  const int grid_size = subdiv_ccg.grid_size;
  if (num_vertices == 0) {
    /* Early output, nothing to do in this case. */
    return;
  }
  subdiv_ccg_allocate_adjacent_vertices(subdiv_ccg, num_vertices);
  /* Store adjacency for all faces. */
  for (const int face_index : faces.index_range()) {
    const IndexRange face = faces[face_index];
    const int num_face_grids = face.size();
    const OpenSubdiv::Far::ConstIndexArray face_vertices =
        topology_refiner->base_level().GetFaceVertices(face_index);
    for (int corner = 0; corner < num_face_grids; corner++) {
      const int vertex_index = face_vertices[corner];
      /* Grid which is adjacent to the current corner. */
      const int grid_index = face.start() + corner;
      /* Add new face to the adjacent edge. */
      SubdivCCGAdjacentVertex &adjacent_vertex = subdiv_ccg.adjacent_verts[vertex_index];
      subdiv_ccg_adjacent_vertex_add_face(
          adjacent_vertex, grid_index, grid_size - 1, grid_size - 1);
    }
  }
}

static void subdiv_ccg_init_faces_neighborhood(SubdivCCG &subdiv_ccg)
{
  subdiv_ccg_init_faces_edge_neighborhood(subdiv_ccg);
  subdiv_ccg_init_faces_vertex_neighborhood(subdiv_ccg);
}

#endif

/** \} */

/* -------------------------------------------------------------------- */
/** \name Creation / evaluation
 * \{ */

std::unique_ptr<SubdivCCG> BKE_subdiv_to_ccg(Subdiv &subdiv,
                                             const SubdivToCCGSettings &settings,
                                             const Mesh &coarse_mesh,
                                             SubdivCCGMaskEvaluator *mask_evaluator)
{
#ifdef WITH_OPENSUBDIV
  stats_begin(&subdiv.stats, SUBDIV_STATS_SUBDIV_TO_CCG);
  std::unique_ptr<SubdivCCG> subdiv_ccg = std::make_unique<SubdivCCG>();
  subdiv_ccg->subdiv = &subdiv;
  subdiv_ccg->level = bitscan_forward_i(settings.resolution - 1);
  subdiv_ccg->grid_size = grid_size_from_level(subdiv_ccg->level);
  subdiv_ccg->grid_area = subdiv_ccg->grid_size * subdiv_ccg->grid_size;
  subdiv_ccg->faces = coarse_mesh.faces();
  subdiv_ccg->grids_num = subdiv_ccg->faces.total_size();
  subdiv_ccg->grid_to_face_map = coarse_mesh.corner_to_face_map();
  if (coarse_mesh.corners_num) {
    BLI_assert(subdiv.topology_refiner);
    subdiv_ccg_alloc_elements(*subdiv_ccg, subdiv, settings);
    subdiv_ccg_init_faces_neighborhood(*subdiv_ccg);
    if (!subdiv_ccg_evaluate_grids(*subdiv_ccg, subdiv, mask_evaluator)) {
      stats_end(&subdiv.stats, SUBDIV_STATS_SUBDIV_TO_CCG);
      return nullptr;
    }
  }
  stats_end(&subdiv.stats, SUBDIV_STATS_SUBDIV_TO_CCG);
  return subdiv_ccg;
#else
  UNUSED_VARS(subdiv, settings, coarse_mesh, mask_evaluator);
  return {};
#endif
}

Mesh *BKE_subdiv_to_ccg_mesh(Subdiv &subdiv,
                             const SubdivToCCGSettings &settings,
                             const Mesh &coarse_mesh)
{
  /* Make sure evaluator is ready. */
  stats_begin(&subdiv.stats, SUBDIV_STATS_SUBDIV_TO_CCG);
  if (!eval_begin_from_mesh(&subdiv, &coarse_mesh, SUBDIV_EVALUATOR_TYPE_CPU)) {
    if (coarse_mesh.faces_num) {
      return nullptr;
    }
  }
  stats_end(&subdiv.stats, SUBDIV_STATS_SUBDIV_TO_CCG);
  SubdivCCGMaskEvaluator mask_evaluator;
  bool has_mask = BKE_subdiv_ccg_mask_init_from_paint(&mask_evaluator, &coarse_mesh);
  std::unique_ptr<SubdivCCG> subdiv_ccg = BKE_subdiv_to_ccg(
      subdiv, settings, coarse_mesh, has_mask ? &mask_evaluator : nullptr);
  if (has_mask) {
    mask_evaluator.free(&mask_evaluator);
  }
  if (!subdiv_ccg) {
    return nullptr;
  }
  Mesh *result = BKE_mesh_copy_for_eval(coarse_mesh);
  result->runtime->subdiv_ccg = std::move(subdiv_ccg);
  return result;
}


CCGKey BKE_subdiv_ccg_key(const SubdivCCG & /*subdiv_ccg*/, int level)
{
#ifdef WITH_OPENSUBDIV
  /* Most #CCGKey fields are unused for #SubdivCCG but still used in other areas of Blender.
   * Initialize them to invalid values to catch mistaken use more easily. */
  CCGKey key;
  key.level = level;
  key.elem_size = -1;
  key.grid_size = grid_size_from_level(level);
  key.grid_area = key.grid_size * key.grid_size;
  key.grid_bytes = -1;

  key.normal_offset = -1;
  key.mask_offset = -1;

  key.has_normals = false;
  key.has_mask = false;
  return key;
#else
  UNUSED_VARS(level);
  return {};
#endif
}

CCGKey BKE_subdiv_ccg_key_top_level(const SubdivCCG &subdiv_ccg)
{
  return BKE_subdiv_ccg_key(subdiv_ccg, subdiv_ccg.level);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Normals
 * \{ */

#ifdef WITH_OPENSUBDIV

/* Evaluate high-res face normals, for faces which corresponds to grid elements
 *
 *   {(x, y), {x + 1, y}, {x + 1, y + 1}, {x, y + 1}}
 *
 * The result is stored in normals storage from TLS. */
static void subdiv_ccg_recalc_inner_face_normals(const SubdivCCG &subdiv_ccg,
                                                 MutableSpan<float3> face_normals,
                                                 const int corner)
{
  const int grid_size = subdiv_ccg.grid_size;
  const int grid_area = subdiv_ccg.grid_area;
  const int grid_size_1 = grid_size - 1;
  const Span grid_positions = subdiv_ccg.positions.as_span().slice(grid_range(grid_area, corner));
  for (int y = 0; y < grid_size - 1; y++) {
    for (int x = 0; x < grid_size - 1; x++) {
      const int face_index = y * grid_size_1 + x;
      float *face_normal = face_normals[face_index];
      normal_quad_v3(face_normal,
                     grid_positions[CCG_grid_xy_to_index(grid_size, x, y + 1)],
                     grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y + 1)],
                     grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y)],
                     grid_positions[CCG_grid_xy_to_index(grid_size, x, y)]);
    }
  }
}

/* Average normals at every grid element, using adjacent faces normals. */
static void subdiv_ccg_average_inner_face_normals(SubdivCCG &subdiv_ccg,
                                                  const Span<float3> face_normals,
                                                  const int corner)
{
  const int grid_size = subdiv_ccg.grid_size;
  const int grid_area = subdiv_ccg.grid_area;
  const int grid_size_1 = grid_size - 1;
  MutableSpan grid_normals = subdiv_ccg.normals.as_mutable_span().slice(
      grid_range(grid_area, corner));
  for (int y = 0; y < grid_size; y++) {
    for (int x = 0; x < grid_size; x++) {
      float normal_acc[3] = {0.0f, 0.0f, 0.0f};
      int counter = 0;
      /* Accumulate normals of all adjacent faces. */
      if (x < grid_size_1 && y < grid_size_1) {
        add_v3_v3(normal_acc, face_normals[y * grid_size_1 + x]);
        counter++;
      }
      if (x >= 1) {
        if (y < grid_size_1) {
          add_v3_v3(normal_acc, face_normals[y * grid_size_1 + (x - 1)]);
          counter++;
        }
        if (y >= 1) {
          add_v3_v3(normal_acc, face_normals[(y - 1) * grid_size_1 + (x - 1)]);
          counter++;
        }
      }
      if (y >= 1 && x < grid_size_1) {
        add_v3_v3(normal_acc, face_normals[(y - 1) * grid_size_1 + x]);
        counter++;
      }
      /* Normalize and store. */
      mul_v3_v3fl(grid_normals[CCG_grid_xy_to_index(grid_size, x, y)], normal_acc, 1.0f / counter);
    }
  }
}

/* Recalculate normals which corresponds to non-boundaries elements of grids. */
static void subdiv_ccg_recalc_inner_grid_normals(SubdivCCG &subdiv_ccg, const IndexMask &face_mask)
{
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);

  const int grid_size_1 = subdiv_ccg.grid_size - 1;
  threading::EnumerableThreadSpecific<Array<float3>> face_normals_tls(
      [&]() { return Array<float3>(grid_size_1 * grid_size_1); });

  const OffsetIndices<int> faces = subdiv_ccg.faces;
  /* High multires levels: a few faces of huge grids, so the grids go to threads one by one. */
  const bool big_grids = subdiv_ccg.grid_area >= 4096;
  face_mask.foreach_segment(
      [&](const IndexMaskSegment segment) {
        for (const int face_index : segment) {
          const IndexRange face = faces[face_index];
          threading::parallel_for(face, big_grids ? 1 : face.size(), [&](const IndexRange grids) {
            MutableSpan<float3> face_normals = face_normals_tls.local();
            for (const int grid_index : grids) {
              subdiv_ccg_recalc_inner_face_normals(subdiv_ccg, face_normals, grid_index);
              subdiv_ccg_average_inner_face_normals(subdiv_ccg, face_normals, grid_index);
            }
          });
          subdiv_ccg_average_inner_face_grids(subdiv_ccg, key, face);
        }
      },
      exec_mode::grain_size(big_grids ? 1 : 512));
}

#endif

void BKE_subdiv_ccg_recalc_normals(SubdivCCG &subdiv_ccg)
{
#ifdef WITH_OPENSUBDIV
  if (subdiv_ccg.normals.is_empty()) {
    /* Grids don't have normals, can do early output. */
    return;
  }
  subdiv_ccg_recalc_inner_grid_normals(subdiv_ccg, subdiv_ccg.faces.index_range());
  BKE_subdiv_ccg_average_grids(subdiv_ccg);
#else
  UNUSED_VARS(subdiv_ccg);
#endif
}

void BKE_subdiv_ccg_update_normals(SubdivCCG &subdiv_ccg, const IndexMask &face_mask)
{
#ifdef WITH_OPENSUBDIV
  if (subdiv_ccg.normals.is_empty()) {
    /* Grids don't have normals, can do early output. */
    return;
  }
  if (face_mask.is_empty()) {
    /* No faces changed, so nothing to do here. */
    return;
  }
  subdiv_ccg_recalc_inner_grid_normals(subdiv_ccg, face_mask);

  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  subdiv_ccg_average_faces_boundaries_and_corners(subdiv_ccg, key, face_mask);
#else
  UNUSED_VARS(subdiv_ccg, face_mask);
#endif
}

#ifdef WITH_OPENSUBDIV

/* -------------------------------------------------------------------- */
/** \name Normals of moved tiles only
 *
 * A sculpt stroke moves a small part of a multires grid. A vertex's normal is the average of the
 * normals of its (up to four) quads, so it can change only when a vertex of one of those quads
 * moved: that is, in the tiles (#bke::pbvh::GRID_TILE quads square) that moved, and on their far
 * edges. The grids' edges are averaged with their neighbors (positions too) after the normals are
 * made, so the vertices within one of a grid's edge are always made again, as the full update
 * does. Everything else is left as it is, and is what the full update would make, bit for bit.
 * \{ */

static float3 grid_quad_normal(const Span<float3> grid_positions,
                               const int grid_size,
                               const int x,
                               const int y)
{
  float3 normal;
  normal_quad_v3(normal,
                 grid_positions[CCG_grid_xy_to_index(grid_size, x, y + 1)],
                 grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y + 1)],
                 grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y)],
                 grid_positions[CCG_grid_xy_to_index(grid_size, x, y)]);
  return normal;
}

/** #subdiv_ccg_average_inner_face_normals for one element, the same sums in the same order. */
template<typename FaceNormalFn>
static float3 grid_vert_normal(const int grid_size,
                               const int x,
                               const int y,
                               const FaceNormalFn &face_normal)
{
  const int grid_size_1 = grid_size - 1;
  float normal_acc[3] = {0.0f, 0.0f, 0.0f};
  int counter = 0;
  if (x < grid_size_1 && y < grid_size_1) {
    const float3 n = face_normal(x, y);
    add_v3_v3(normal_acc, n);
    counter++;
  }
  if (x >= 1) {
    if (y < grid_size_1) {
      const float3 n = face_normal(x - 1, y);
      add_v3_v3(normal_acc, n);
      counter++;
    }
    if (y >= 1) {
      const float3 n = face_normal(x - 1, y - 1);
      add_v3_v3(normal_acc, n);
      counter++;
    }
  }
  if (y >= 1 && x < grid_size_1) {
    const float3 n = face_normal(x, y - 1);
    add_v3_v3(normal_acc, n);
    counter++;
  }
  float3 normal;
  mul_v3_v3fl(normal, normal_acc, 1.0f / counter);
  return normal;
}

/**
 * The tiles whose vertices' normals a grid's moved tiles change. Each vertex is made by one tile,
 * its own (its quads' first one; the last row and column of the grid go to the last tiles). A
 * moved tile's far-edge vertices are its +x/+y neighbors'.
 */
static Vector<int> grid_normal_tiles(const int grid_size, const BitSpan moved_tiles)
{
  const int tiles = bke::pbvh::grid_tiles(grid_size);
  const int last_tile = tiles - 1;
  BitVector<> todo(int64_t(tiles) * tiles, false);
  for (const int ty : IndexRange(tiles)) {
    for (const int tx : IndexRange(tiles)) {
      if (!moved_tiles[ty * tiles + tx]) {
        continue;
      }
      const int tx1 = std::min(tx + 1, last_tile), ty1 = std::min(ty + 1, last_tile);
      todo[ty * tiles + tx].set();
      todo[ty * tiles + tx1].set();
      todo[ty1 * tiles + tx].set();
      todo[ty1 * tiles + tx1].set();
    }
  }
  Vector<int> todo_tiles;
  for (const int64_t i : todo.index_range()) {
    if (todo[i]) {
      todo_tiles.append(int(i));
    }
  }
  return todo_tiles;
}

/** `inner_done`: the tiles' vertices off the band were made on the GPU; the band is left. */
static void recalc_grid_normals_in_tiles(SubdivCCG &subdiv_ccg,
                                         const int grid,
                                         const BitSpan moved_tiles,
                                         const bool inner_done)
{
  const int grid_size = subdiv_ccg.grid_size;
  const int grid_area = subdiv_ccg.grid_area;
  const Span<float3> grid_positions = subdiv_ccg.positions.as_span().slice(
      grid_range(grid_area, grid));
  MutableSpan<float3> grid_normals = subdiv_ccg.normals.as_mutable_span().slice(
      grid_range(grid_area, grid));
  const int tiles = bke::pbvh::grid_tiles(grid_size);
  const int last_tile = tiles - 1;
  Vector<int> todo_tiles;
  if (!inner_done) {
    todo_tiles = grid_normal_tiles(grid_size, moved_tiles);
  }

  /* The band within one of the grid's edges is made separately (below), always. */
  auto in_band = [&](const int x, const int y) {
    return x <= 1 || y <= 1 || x >= grid_size - 2 || y >= grid_size - 2;
  };
  auto make_band = [&]() {
    auto face_normal = [&](const int x, const int y) {
      return grid_quad_normal(grid_positions, grid_size, x, y);
    };
    for (const int y : IndexRange(grid_size)) {
      const bool band_row = y <= 1 || y >= grid_size - 2;
      if (band_row) {
        for (const int x : IndexRange(grid_size)) {
          grid_normals[CCG_grid_xy_to_index(grid_size, x, y)] = grid_vert_normal(
              grid_size, x, y, face_normal);
        }
      }
      else {
        for (const int x : {0, 1, grid_size - 2, grid_size - 1}) {
          grid_normals[CCG_grid_xy_to_index(grid_size, x, y)] = grid_vert_normal(
              grid_size, x, y, face_normal);
        }
      }
    }
  };

  constexpr int face_span = bke::pbvh::GRID_TILE + 2;
  threading::parallel_for(IndexRange(todo_tiles.size() + 1), 4, [&](const IndexRange range) {
    std::array<float3, face_span * face_span> face_normals;
    for (const int64_t unit : range) {
      if (unit == todo_tiles.size()) {
        make_band();
        continue;
      }
      const int tile = todo_tiles[unit];
      const int tx = tile % tiles, ty = tile / tiles;
      const int x0 = tx * bke::pbvh::GRID_TILE, y0 = ty * bke::pbvh::GRID_TILE;
      const int x1 = tx == last_tile ? grid_size : x0 + bke::pbvh::GRID_TILE;
      const int y1 = ty == last_tile ? grid_size : y0 + bke::pbvh::GRID_TILE;
      /* The quads around the tile's vertices. */
      const int qx0 = std::max(x0 - 1, 0), qy0 = std::max(y0 - 1, 0);
      const int qx1 = std::min(x1 - 1, grid_size - 2), qy1 = std::min(y1 - 1, grid_size - 2);
      const int width = qx1 - qx0 + 1;
      for (int qy = qy0; qy <= qy1; qy++) {
        for (int qx = qx0; qx <= qx1; qx++) {
          face_normals[(qy - qy0) * width + (qx - qx0)] = grid_quad_normal(
              grid_positions, grid_size, qx, qy);
        }
      }
      auto face_normal = [&](const int x, const int y) {
        return face_normals[(y - qy0) * width + (x - qx0)];
      };
      for (int y = y0; y < y1; y++) {
        for (int x = x0; x < x1; x++) {
          if (in_band(x, y)) {
            continue;
          }
          grid_normals[CCG_grid_xy_to_index(grid_size, x, y)] = grid_vert_normal(
              grid_size, x, y, face_normal);
        }
      }
    }
  });
}

void subdiv_ccg_update_normals_in_tiles(SubdivCCG &subdiv_ccg,
                                        const IndexMask &full_faces,
                                        const IndexMask &tile_faces,
                                        const Map<int, BitSpan> &grid_tiles)
{
  if (subdiv_ccg.normals.is_empty()) {
    return;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (bke::sculpt_timing::enabled()) {
    bke::sculpt_timing::g_totals.normal_updates++;
  }
  if (!full_faces.is_empty()) {
    bke::sculpt_timing::Scope full_timing(bke::sculpt_timing::NormalsFull);
    subdiv_ccg_recalc_inner_grid_normals(subdiv_ccg, full_faces);
  }
  const OffsetIndices<int> faces = subdiv_ccg.faces;
  /* SHARiT: the tiles' inner vertices on the GPU when it takes them. */
  bool inner_done = false;
  if (subdiv_ccg_gpu_tile_normals && !grid_tiles.is_empty()) {
    bke::sculpt_timing::Scope gpu_timing(bke::sculpt_timing::NormalsGpu);
    Vector<uint32_t> tasks;
    const int tiles = bke::pbvh::grid_tiles(subdiv_ccg.grid_size);
    tile_faces.foreach_index([&](const int face_index) {
      for (const int grid : faces[face_index]) {
        if (const BitSpan *moved = grid_tiles.lookup_ptr(grid)) {
          for (const int tile : grid_normal_tiles(subdiv_ccg.grid_size, *moved)) {
            tasks.append(uint32_t(grid));
            tasks.append(uint32_t(tile % tiles) | (uint32_t(tile / tiles) << 16));
          }
        }
      }
    });
    inner_done = subdiv_ccg_gpu_tile_normals(subdiv_ccg, tasks);
  }
  std::optional<bke::sculpt_timing::Scope> tiles_timing(std::in_place,
                                                         bke::sculpt_timing::NormalsTiles);
  tile_faces.foreach_index(
      [&](const int face_index) {
        const IndexRange face = faces[face_index];
        for (const int grid : face) {
          if (const BitSpan *tiles = grid_tiles.lookup_ptr(grid)) {
            recalc_grid_normals_in_tiles(subdiv_ccg, grid, *tiles, inner_done);
          }
          else {
            Array<float3> face_normals((subdiv_ccg.grid_size - 1) * (subdiv_ccg.grid_size - 1));
            subdiv_ccg_recalc_inner_face_normals(subdiv_ccg, face_normals, grid);
            subdiv_ccg_average_inner_face_normals(subdiv_ccg, face_normals, grid);
          }
        }
        subdiv_ccg_average_inner_face_grids(subdiv_ccg, key, face);
      },
      exec_mode::grain_size(1));
  tiles_timing.reset();
  bke::sculpt_timing::Scope stitch_timing(bke::sculpt_timing::NormalsStitch);
  IndexMaskMemory memory;
  const IndexMask all_faces = IndexMask::from_union(full_faces, tile_faces, memory);
  if (!all_faces.is_empty()) {
    subdiv_ccg_average_faces_boundaries_and_corners(subdiv_ccg, key, all_faces);
  }
}

void subdiv_ccg_verify_grid_normals(const SubdivCCG &subdiv_ccg,
                                    const int grid,
                                    int64_t &r_checked,
                                    int64_t &r_differ,
                                    int64_t &r_far,
                                    float &r_worst)
{
  /* The vertices not on a grid edge's band (their normals are never averaged) against their
   * normals made from scratch. */
  const int grid_size = subdiv_ccg.grid_size;
  const Span<float3> grid_positions = subdiv_ccg.positions.as_span().slice(
      grid_range(subdiv_ccg.grid_area, grid));
  const Span<float3> grid_normals = subdiv_ccg.normals.as_span().slice(
      grid_range(subdiv_ccg.grid_area, grid));
  auto face_normal = [&](const int x, const int y) {
    return grid_quad_normal(grid_positions, grid_size, x, y);
  };
  for (int y = 2; y < grid_size - 2; y++) {
    for (int x = 2; x < grid_size - 2; x++) {
      const float3 expected = grid_vert_normal(grid_size, x, y, face_normal);
      const float3 &stored = grid_normals[CCG_grid_xy_to_index(grid_size, x, y)];
      r_checked++;
      if (expected != stored) {
        r_differ++;
        const float d = math::distance(expected, stored);
        r_worst = std::max(r_worst, d);
        r_far += d > 1e-5f ? 1 : 0;
      }
    }
  }
}

/** \} */

#endif

/** \} */

/* -------------------------------------------------------------------- */
/** \name Boundary averaging/stitching
 * \{ */

#ifdef WITH_OPENSUBDIV

static void average_grid_element_value_v3(float a[3], float b[3])
{
  add_v3_v3(a, b);
  mul_v3_fl(a, 0.5f);
  copy_v3_v3(b, a);
}

static void average_grid_element(SubdivCCG &subdiv_ccg,
                                 const int grid_element_a,
                                 const int grid_element_b)
{
  average_grid_element_value_v3(subdiv_ccg.positions[grid_element_a],
                                subdiv_ccg.positions[grid_element_b]);
  if (!subdiv_ccg.normals.is_empty()) {
    average_grid_element_value_v3(subdiv_ccg.normals[grid_element_a],
                                  subdiv_ccg.normals[grid_element_b]);
  }
  if (!subdiv_ccg.masks.is_empty()) {
    float mask = (subdiv_ccg.masks[grid_element_a] + subdiv_ccg.masks[grid_element_b]) * 0.5f;
    subdiv_ccg.masks[grid_element_a] = mask;
    subdiv_ccg.masks[grid_element_b] = mask;
  }
}

/* Accumulator to hold data during averaging. */
struct GridElementAccumulator {
  float3 co;
  float3 no;
  float mask;
};

static void element_accumulator_init(GridElementAccumulator &accumulator)
{
  zero_v3(accumulator.co);
  zero_v3(accumulator.no);
  accumulator.mask = 0.0f;
}

static void element_accumulator_add(GridElementAccumulator &accumulator,
                                    const SubdivCCG &subdiv_ccg,
                                    const int elem)
{
  accumulator.co += subdiv_ccg.positions[elem];
  if (!subdiv_ccg.normals.is_empty()) {
    accumulator.no += subdiv_ccg.normals[elem];
  }
  if (!subdiv_ccg.masks.is_empty()) {
    accumulator.mask += subdiv_ccg.masks[elem];
  }
}

static void element_accumulator_mul_fl(GridElementAccumulator &accumulator, const float f)
{
  mul_v3_fl(accumulator.co, f);
  mul_v3_fl(accumulator.no, f);
  accumulator.mask *= f;
}

static void element_accumulator_copy(SubdivCCG &subdiv_ccg,
                                     const int destination,
                                     const GridElementAccumulator &accumulator)
{
  subdiv_ccg.positions[destination] = accumulator.co;
  if (!subdiv_ccg.normals.is_empty()) {
    subdiv_ccg.normals[destination] = accumulator.no;
  }
  if (!subdiv_ccg.masks.is_empty()) {
    subdiv_ccg.masks[destination] = accumulator.mask;
  }
}

static void subdiv_ccg_average_inner_face_grids(SubdivCCG &subdiv_ccg,
                                                const CCGKey &key,
                                                const IndexRange face)
{
  const int num_face_grids = face.size();
  const int grid_size = subdiv_ccg.grid_size;
  int prev_grid = face.start() + num_face_grids - 1;
  /* Average boundary between neighbor grid. */
  for (const int grid : face) {
    for (int i = 1; i < grid_size; i++) {
      const int prev_grid_element = grid_xy_to_vert(key, prev_grid, i, 0);
      const int grid_element = grid_xy_to_vert(key, grid, 0, i);
      average_grid_element(subdiv_ccg, prev_grid_element, grid_element);
    }
    prev_grid = grid;
  }
  /* Average all grids centers into a single accumulator, and share it.
   * Guarantees correct and smooth averaging in the center. */
  GridElementAccumulator center_accumulator;
  element_accumulator_init(center_accumulator);
  for (const int grid : face) {
    const int grid_center_element = grid_xy_to_vert(key, grid, 0, 0);
    element_accumulator_add(center_accumulator, subdiv_ccg, grid_center_element);
  }
  element_accumulator_mul_fl(center_accumulator, 1.0f / num_face_grids);
  for (const int grid : face) {
    const int grid_center_element = grid_xy_to_vert(key, grid, 0, 0);
    element_accumulator_copy(subdiv_ccg, grid_center_element, center_accumulator);
  }
}

static void subdiv_ccg_average_grids_boundary(SubdivCCG &subdiv_ccg,
                                              const CCGKey &key,
                                              const SubdivCCGAdjacentEdge &adjacent_edge,
                                              MutableSpan<GridElementAccumulator> accumulators)
{
  const int num_adjacent_faces = adjacent_edge.boundary_coords.size();
  const int grid_size2 = subdiv_ccg.grid_size * 2;
  if (num_adjacent_faces == 1) {
    /* Nothing to average with. */
    return;
  }
  for (int i = 1; i < grid_size2 - 1; i++) {
    element_accumulator_init(accumulators[i]);
  }
  for (int face_index = 0; face_index < num_adjacent_faces; face_index++) {
    for (int i = 1; i < grid_size2 - 1; i++) {
      const int grid_element = adjacent_edge.boundary_coords[face_index][i].to_index(key);
      element_accumulator_add(accumulators[i], subdiv_ccg, grid_element);
    }
  }
  for (int i = 1; i < grid_size2 - 1; i++) {
    element_accumulator_mul_fl(accumulators[i], 1.0f / num_adjacent_faces);
  }
  /* Copy averaged value to all the other faces. */
  for (int face_index = 0; face_index < num_adjacent_faces; face_index++) {
    for (int i = 1; i < grid_size2 - 1; i++) {
      const int grid_element = adjacent_edge.boundary_coords[face_index][i].to_index(key);
      element_accumulator_copy(subdiv_ccg, grid_element, accumulators[i]);
    }
  }
}

static void subdiv_ccg_average_grids_corners(SubdivCCG &subdiv_ccg,
                                             const CCGKey &key,
                                             const SubdivCCGAdjacentVertex &adjacent_vertex)
{
  const int num_adjacent_faces = adjacent_vertex.corner_coords.size();
  if (num_adjacent_faces == 1) {
    /* Nothing to average with. */
    return;
  }
  GridElementAccumulator accumulator;
  element_accumulator_init(accumulator);
  for (int face_index = 0; face_index < num_adjacent_faces; face_index++) {
    const int grid_element = adjacent_vertex.corner_coords[face_index].to_index(key);
    element_accumulator_add(accumulator, subdiv_ccg, grid_element);
  }
  element_accumulator_mul_fl(accumulator, 1.0f / num_adjacent_faces);
  /* Copy averaged value to all the other faces. */
  for (int face_index = 0; face_index < num_adjacent_faces; face_index++) {
    const int grid_element = adjacent_vertex.corner_coords[face_index].to_index(key);
    element_accumulator_copy(subdiv_ccg, grid_element, accumulator);
  }
}

static void subdiv_ccg_average_boundaries(SubdivCCG &subdiv_ccg,
                                          const CCGKey &key,
                                          const IndexMask &adjacent_edge_mask)
{
  threading::EnumerableThreadSpecific<Array<GridElementAccumulator>> all_accumulators(
      [&]() { return Array<GridElementAccumulator>(subdiv_ccg.grid_size * 2); });

  adjacent_edge_mask.foreach_segment(
      [&](const IndexMaskSegment segment) {
        MutableSpan<GridElementAccumulator> accumulators = all_accumulators.local();
        for (const int i : segment) {
          const SubdivCCGAdjacentEdge &adjacent_edge = subdiv_ccg.adjacent_edges[i];
          subdiv_ccg_average_grids_boundary(subdiv_ccg, key, adjacent_edge, accumulators);
        }
      },
      exec_mode::grain_size(1024));
}

static void subdiv_ccg_average_corners(SubdivCCG &subdiv_ccg,
                                       const CCGKey &key,
                                       const IndexMask &adjacent_vert_mask)
{
  adjacent_vert_mask.foreach_index(
      [&](const int i) {
        const SubdivCCGAdjacentVertex &adjacent_vert = subdiv_ccg.adjacent_verts[i];
        subdiv_ccg_average_grids_corners(subdiv_ccg, key, adjacent_vert);
      },
      exec_mode::grain_size(1024));
}

static void subdiv_ccg_average_inner_faces(SubdivCCG &subdiv_ccg,
                                           const CCGKey &key,
                                           const IndexMask &face_mask)
{
  face_mask.foreach_index(
      [&](const int face_index) {
        subdiv_ccg_average_inner_face_grids(subdiv_ccg, key, subdiv_ccg.faces[face_index]);
      },
      exec_mode::grain_size(512));
}

#endif

void BKE_subdiv_ccg_average_grids(SubdivCCG &subdiv_ccg)
{
#ifdef WITH_OPENSUBDIV
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  /* Average inner boundaries of grids (within one face), across faces
   * from different face-corners. */
  subdiv_ccg_average_inner_faces(subdiv_ccg, key, subdiv_ccg.faces.index_range());
  subdiv_ccg_average_boundaries(subdiv_ccg, key, subdiv_ccg.adjacent_edges.index_range());
  subdiv_ccg_average_corners(subdiv_ccg, key, subdiv_ccg.adjacent_verts.index_range());
#else
  UNUSED_VARS(subdiv_ccg);
#endif
}

#ifdef WITH_OPENSUBDIV

static void subdiv_ccg_affected_face_adjacency(SubdivCCG &subdiv_ccg,
                                               const IndexMask &face_mask,
                                               Set<int> &adjacent_verts,
                                               Set<int> &adjacent_edges)
{
  Subdiv *subdiv = subdiv_ccg.subdiv;
  const opensubdiv::TopologyRefinerImpl *topology_refiner = subdiv->topology_refiner;

  face_mask.foreach_index([&](const int face_index) {
    const OpenSubdiv::Far::ConstIndexArray face_vertices =
        topology_refiner->base_level().GetFaceVertices(face_index);
    adjacent_verts.add_multiple({face_vertices.begin(), face_vertices.size()});

    const OpenSubdiv::Far::ConstIndexArray face_edges =
        topology_refiner->base_level().GetFaceEdges(face_index);
    adjacent_edges.add_multiple({face_edges.begin(), face_edges.size()});
  });
}

void subdiv_ccg_average_faces_boundaries_and_corners(SubdivCCG &subdiv_ccg,
                                                     const CCGKey &key,
                                                     const IndexMask &face_mask)
{
  if (face_mask.size() == subdiv_ccg.faces.size()) {
    /* Avoid mask building for complete masks. */
    subdiv_ccg_average_boundaries(subdiv_ccg, key, subdiv_ccg.adjacent_edges.index_range());
    subdiv_ccg_average_corners(subdiv_ccg, key, subdiv_ccg.adjacent_verts.index_range());
    return;
  }

  Set<int> adjacent_vert_set;
  Set<int> adjacent_edge_set;
  subdiv_ccg_affected_face_adjacency(subdiv_ccg, face_mask, adjacent_vert_set, adjacent_edge_set);

  Vector<int> adjacent_verts(adjacent_vert_set.begin(), adjacent_vert_set.end());
  Vector<int> adjacent_edges(adjacent_edge_set.begin(), adjacent_edge_set.end());

  std::ranges::sort(adjacent_verts);
  std::ranges::sort(adjacent_edges);

  IndexMaskMemory memory;
  subdiv_ccg_average_boundaries(
      subdiv_ccg, key, IndexMask::from_indices(adjacent_edges.as_span(), memory));

  subdiv_ccg_average_corners(
      subdiv_ccg, key, IndexMask::from_indices(adjacent_verts.as_span(), memory));
}

#endif

void BKE_subdiv_ccg_average_stitch_faces(SubdivCCG &subdiv_ccg, const IndexMask &face_mask)
{
#ifdef WITH_OPENSUBDIV
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  subdiv_ccg_average_inner_faces(subdiv_ccg, key, face_mask);
  subdiv_ccg_average_faces_boundaries_and_corners(subdiv_ccg, key, face_mask);
#else
  UNUSED_VARS(subdiv_ccg, face_mask);
#endif
}

void BKE_subdiv_ccg_topology_counters(const SubdivCCG &subdiv_ccg,
                                      int &r_num_vertices,
                                      int &r_num_edges,
                                      int &r_num_faces,
                                      int &r_num_loops)
{
  const int num_grids = subdiv_ccg.grids_num;
  const int grid_size = subdiv_ccg.grid_size;
  const int grid_area = grid_size * grid_size;
  const int num_edges_per_grid = 2 * (grid_size * (grid_size - 1));
  r_num_vertices = num_grids * grid_area;
  r_num_edges = num_grids * num_edges_per_grid;
  r_num_faces = num_grids * (grid_size - 1) * (grid_size - 1);
  r_num_loops = r_num_faces * 4;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Neighbors
 * \{ */

void BKE_subdiv_ccg_print_coord(const char *message, const SubdivCCGCoord &coord)
{
  printf("%s: grid index: %d, coord: (%d, %d)\n", message, coord.grid_index, coord.x, coord.y);
}

bool BKE_subdiv_ccg_check_coord_valid(const SubdivCCG &subdiv_ccg, const SubdivCCGCoord &coord)
{
  if (coord.grid_index < 0 || coord.grid_index >= subdiv_ccg.grids_num) {
    return false;
  }
  const int grid_size = subdiv_ccg.grid_size;
  if (coord.x < 0 || coord.x >= grid_size) {
    return false;
  }
  if (coord.y < 0 || coord.y >= grid_size) {
    return false;
  }
  return true;
}

BLI_INLINE void subdiv_ccg_neighbors_init(SubdivCCGNeighbors &neighbors,
                                          const int num_unique,
                                          const int num_duplicates)
{
  const int size = num_unique + num_duplicates;
  neighbors.coords.reinitialize(size);
  neighbors.num_duplicates = num_duplicates;
}

/* Check whether given coordinate belongs to a grid corner. */
BLI_INLINE bool is_corner_grid_coord(const SubdivCCG &subdiv_ccg, const SubdivCCGCoord &coord)
{
  const int grid_size_1 = subdiv_ccg.grid_size - 1;
  return (coord.x == 0 && coord.y == 0) || (coord.x == 0 && coord.y == grid_size_1) ||
         (coord.x == grid_size_1 && coord.y == grid_size_1) ||
         (coord.x == grid_size_1 && coord.y == 0);
}

/* Check whether given coordinate belongs to a grid boundary. */
BLI_INLINE bool is_boundary_grid_coord(const SubdivCCG &subdiv_ccg, const SubdivCCGCoord &coord)
{
  const int grid_size_1 = subdiv_ccg.grid_size - 1;
  return coord.x == 0 || coord.y == 0 || coord.x == grid_size_1 || coord.y == grid_size_1;
}

/* Check whether coordinate is at the boundary between two grids of the same face. */
BLI_INLINE bool is_inner_edge_grid_coordinate(const SubdivCCG &subdiv_ccg,
                                              const SubdivCCGCoord &coord)
{
  const int grid_size_1 = subdiv_ccg.grid_size - 1;
  if (coord.x == 0) {
    return coord.y > 0 && coord.y < grid_size_1;
  }
  if (coord.y == 0) {
    return coord.x > 0 && coord.x < grid_size_1;
  }
  return false;
}

BLI_INLINE SubdivCCGCoord coord_at_prev_row(const SubdivCCG & /*subdiv_ccg*/,
                                            const SubdivCCGCoord &coord)
{
  BLI_assert(coord.y > 0);
  SubdivCCGCoord result = coord;
  result.y -= 1;
  return result;
}
BLI_INLINE SubdivCCGCoord coord_at_next_row(const SubdivCCG &subdiv_ccg,
                                            const SubdivCCGCoord &coord)
{
  UNUSED_VARS_NDEBUG(subdiv_ccg);
  BLI_assert(coord.y < subdiv_ccg.grid_size - 1);
  SubdivCCGCoord result = coord;
  result.y += 1;
  return result;
}

BLI_INLINE SubdivCCGCoord coord_at_prev_col(const SubdivCCG & /*subdiv_ccg*/,
                                            const SubdivCCGCoord &coord)
{
  BLI_assert(coord.x > 0);
  SubdivCCGCoord result = coord;
  result.x -= 1;
  return result;
}
BLI_INLINE SubdivCCGCoord coord_at_next_col(const SubdivCCG &subdiv_ccg,
                                            const SubdivCCGCoord &coord)
{
  UNUSED_VARS_NDEBUG(subdiv_ccg);
  BLI_assert(coord.x < subdiv_ccg.grid_size - 1);
  SubdivCCGCoord result = coord;
  result.x += 1;
  return result;
}

#ifdef WITH_OPENSUBDIV

/* For the input coordinate which is at the boundary of the grid do one step inside. */
static SubdivCCGCoord coord_step_inside_from_boundary(const SubdivCCG &subdiv_ccg,
                                                      const SubdivCCGCoord &coord)

{
  SubdivCCGCoord result = coord;
  const int grid_size_1 = subdiv_ccg.grid_size - 1;
  if (result.x == grid_size_1) {
    --result.x;
  }
  else if (result.y == grid_size_1) {
    --result.y;
  }
  else if (result.x == 0) {
    ++result.x;
  }
  else if (result.y == 0) {
    ++result.y;
  }
  else {
    BLI_assert_msg(0, "non-boundary element given");
  }
  return result;
}

BLI_INLINE
int next_grid_index_from_coord(const SubdivCCG &subdiv_ccg, const SubdivCCGCoord &coord)
{
  const IndexRange face = subdiv_ccg.faces[subdiv_ccg.grid_to_face_map[coord.grid_index]];
  const int face_grid_index = coord.grid_index;
  int next_face_grid_index = face_grid_index + 1 - face.start();
  if (next_face_grid_index == face.size()) {
    next_face_grid_index = 0;
  }
  return face.start() + next_face_grid_index;
}
BLI_INLINE int prev_grid_index_from_coord(const SubdivCCG &subdiv_ccg, const SubdivCCGCoord &coord)
{
  const IndexRange face = subdiv_ccg.faces[subdiv_ccg.grid_to_face_map[coord.grid_index]];
  const int face_grid_index = coord.grid_index;
  int prev_face_grid_index = face_grid_index - 1 - face.start();
  if (prev_face_grid_index < 0) {
    prev_face_grid_index = face.size() - 1;
  }
  return face.start() + prev_face_grid_index;
}

/* Simple case of getting neighbors of a corner coordinate: the corner is a face center, so
 * can only iterate over grid of a single face, without looking into adjacency. */
static void neighbor_coords_corner_center_get(const SubdivCCG &subdiv_ccg,
                                              const SubdivCCGCoord &coord,
                                              const bool include_duplicates,
                                              SubdivCCGNeighbors &r_neighbors)
{
  const IndexRange face = subdiv_ccg.faces[subdiv_ccg.grid_to_face_map[coord.grid_index]];
  const int num_adjacent_grids = face.size();

  subdiv_ccg_neighbors_init(
      r_neighbors, num_adjacent_grids, (include_duplicates) ? num_adjacent_grids - 1 : 0);

  int duplicate_face_grid_index = num_adjacent_grids;
  for (int face_grid_index = 0; face_grid_index < num_adjacent_grids; ++face_grid_index) {
    SubdivCCGCoord neighbor_coord;
    neighbor_coord.grid_index = face.start() + face_grid_index;
    neighbor_coord.x = 1;
    neighbor_coord.y = 0;
    r_neighbors.coords[face_grid_index] = neighbor_coord;

    if (include_duplicates && neighbor_coord.grid_index != coord.grid_index) {
      neighbor_coord.x = 0;
      r_neighbors.coords[duplicate_face_grid_index++] = neighbor_coord;
    }
  }
}

/* Get index within adjacent_verts array for the given CCG coordinate. */
static int adjacent_vertex_index_from_coord(const SubdivCCG &subdiv_ccg,
                                            const SubdivCCGCoord &coord)
{
  Subdiv *subdiv = subdiv_ccg.subdiv;
  const opensubdiv::TopologyRefinerImpl *topology_refiner = subdiv->topology_refiner;

  const int face_index = subdiv_ccg.grid_to_face_map[coord.grid_index];
  const IndexRange face = subdiv_ccg.faces[face_index];
  const int face_grid_index = coord.grid_index - face.start();

  const OpenSubdiv::Far::ConstIndexArray face_vertices =
      topology_refiner->base_level().GetFaceVertices(face_index);

  const int adjacent_vertex_index = face_vertices[face_grid_index];
  return adjacent_vertex_index;
}

/* The corner is adjacent to a coarse vertex. */
static void neighbor_coords_corner_vertex_get(const SubdivCCG &subdiv_ccg,
                                              const SubdivCCGCoord &coord,
                                              const bool include_duplicates,
                                              SubdivCCGNeighbors &r_neighbors)
{
  Subdiv *subdiv = subdiv_ccg.subdiv;
  const opensubdiv::TopologyRefinerImpl *topology_refiner = subdiv->topology_refiner;

  const int adjacent_vertex_index = adjacent_vertex_index_from_coord(subdiv_ccg, coord);
  const OpenSubdiv::Far::ConstIndexArray vertex_edges =
      topology_refiner->base_level().GetVertexEdges(adjacent_vertex_index);

  const SubdivCCGAdjacentVertex &adjacent_vert = subdiv_ccg.adjacent_verts[adjacent_vertex_index];
  const int num_adjacent_faces = adjacent_vert.corner_coords.size();

  subdiv_ccg_neighbors_init(
      r_neighbors, vertex_edges.size(), (include_duplicates) ? num_adjacent_faces - 1 : 0);

  for (int i = 0; i < vertex_edges.size(); ++i) {
    const int edge_index = vertex_edges[i];

    /* Use very first grid of every edge. */
    const int edge_face_index = 0;

    /* Depending edge orientation we use first (zero-based) or previous-to-last point. */
    const OpenSubdiv::Far::ConstIndexArray edge_vertices_indices =
        topology_refiner->base_level().GetEdgeVertices(edge_index);
    int edge_point_index, duplicate_edge_point_index;
    if (edge_vertices_indices[0] == adjacent_vertex_index) {
      duplicate_edge_point_index = 0;
      edge_point_index = duplicate_edge_point_index + 1;
    }
    else {
      /* Edge "consists" of 2 grids, which makes it 2 * grid_size elements per edge.
       * The index of last edge element is 2 * grid_size - 1 (due to zero-based indices),
       * and we are interested in previous to last element. */
      duplicate_edge_point_index = subdiv_ccg.grid_size * 2 - 1;
      edge_point_index = duplicate_edge_point_index - 1;
    }

    const SubdivCCGAdjacentEdge &adjacent_edge = subdiv_ccg.adjacent_edges[edge_index];
    r_neighbors.coords[i] = adjacent_edge.boundary_coords[edge_face_index][edge_point_index];
  }

  if (include_duplicates) {
    /* Add duplicates of the current grid vertex in adjacent faces if requested. */
    for (int i = 0, duplicate_i = vertex_edges.size(); i < num_adjacent_faces; i++) {
      SubdivCCGCoord neighbor_coord = adjacent_vert.corner_coords[i];
      if (neighbor_coord.grid_index != coord.grid_index) {
        r_neighbors.coords[duplicate_i++] = neighbor_coord;
      }
    }
  }
}

static int adjacent_edge_index_from_coord(const SubdivCCG &subdiv_ccg, const SubdivCCGCoord &coord)
{
  Subdiv *subdiv = subdiv_ccg.subdiv;
  const opensubdiv::TopologyRefinerImpl *topology_refiner = subdiv->topology_refiner;

  const int face_index = subdiv_ccg.grid_to_face_map[coord.grid_index];
  const IndexRange face = subdiv_ccg.faces[face_index];
  const int face_grid_index = coord.grid_index - face.start();

  const OpenSubdiv::Far::ConstIndexArray face_edges = topology_refiner->base_level().GetFaceEdges(
      face_index);

  const int grid_size_1 = subdiv_ccg.grid_size - 1;
  int adjacent_edge_index = -1;
  if (coord.x == grid_size_1) {
    adjacent_edge_index = face_edges[face_grid_index];
  }
  else {
    BLI_assert(coord.y == grid_size_1);
    adjacent_edge_index = face_edges[face_grid_index == 0 ? face.size() - 1 : face_grid_index - 1];
  }

  return adjacent_edge_index;
}

static int adjacent_edge_point_index_from_coord(const SubdivCCG &subdiv_ccg,
                                                const SubdivCCGCoord &coord,
                                                const int adjacent_edge_index)
{
  Subdiv *subdiv = subdiv_ccg.subdiv;
  const opensubdiv::TopologyRefinerImpl *topology_refiner = subdiv->topology_refiner;

  const int adjacent_vertex_index = adjacent_vertex_index_from_coord(subdiv_ccg, coord);
  const OpenSubdiv::Far::ConstIndexArray edge_vertices_indices =
      topology_refiner->base_level().GetEdgeVertices(adjacent_edge_index);

  /* Vertex index of an edge which is used to see whether edge points in the right direction.
   * Tricky part here is that depending whether input coordinate is a maximum X or Y coordinate
   * of the grid we need to use different edge direction.
   * Basically, the edge adjacent to a previous loop needs to point opposite direction. */
  int directional_edge_vertex_index = -1;

  const int grid_size_1 = subdiv_ccg.grid_size - 1;
  int adjacent_edge_point_index = -1;
  if (coord.x == grid_size_1) {
    adjacent_edge_point_index = subdiv_ccg.grid_size - coord.y - 1;
    directional_edge_vertex_index = edge_vertices_indices[0];
  }
  else {
    BLI_assert(coord.y == grid_size_1);
    adjacent_edge_point_index = subdiv_ccg.grid_size + coord.x;
    directional_edge_vertex_index = edge_vertices_indices[1];
  }

  /* Flip the index if the edge points opposite direction. */
  if (adjacent_vertex_index != directional_edge_vertex_index) {
    const int num_edge_points = subdiv_ccg.grid_size * 2;
    adjacent_edge_point_index = num_edge_points - adjacent_edge_point_index - 1;
  }

  return adjacent_edge_point_index;
}

/* Adjacent edge has two points in the middle which corresponds to grid corners, but which are
 * the same point in the final geometry.
 * So need to use extra step when calculating next/previous points, so we don't go from a corner
 * of one grid to a corner of adjacent grid. */
static int next_adjacent_edge_point_index(const SubdivCCG &subdiv_ccg, const int point_index)
{
  if (point_index == subdiv_ccg.grid_size - 1) {
    return point_index + 2;
  }
  return point_index + 1;
}
static int prev_adjacent_edge_point_index(const SubdivCCG &subdiv_ccg, const int point_index)
{
  if (point_index == subdiv_ccg.grid_size) {
    return point_index - 2;
  }
  return point_index - 1;
}

/* When the point index corresponds to a grid corner, returns the point index which corresponds to
 * the corner of the adjacent grid, as the adjacent edge has two separate points for each grid
 * corner at the middle of the edge. */
static int adjacent_grid_corner_point_index_on_edge(const SubdivCCG &subdiv_ccg,
                                                    const int point_index)
{
  if (point_index == subdiv_ccg.grid_size) {
    return point_index - 1;
  }
  return point_index + 1;
}

/* Common implementation of neighbor calculation when input coordinate is at the edge between two
 * coarse faces, but is not at the coarse vertex. */
static void neighbor_coords_edge_get(const SubdivCCG &subdiv_ccg,
                                     const SubdivCCGCoord &coord,
                                     const bool include_duplicates,
                                     SubdivCCGNeighbors &r_neighbors)

{
  const bool is_corner = is_corner_grid_coord(subdiv_ccg, coord);
  const int adjacent_edge_index = adjacent_edge_index_from_coord(subdiv_ccg, coord);
  const SubdivCCGAdjacentEdge *adjacent_edge = &subdiv_ccg.adjacent_edges[adjacent_edge_index];

  /* 2 neighbor points along the edge, plus one inner point per every adjacent grid. */
  const int num_adjacent_faces = adjacent_edge->boundary_coords.size();
  int num_duplicates = 0;
  if (include_duplicates) {
    num_duplicates += num_adjacent_faces - 1;
    if (is_corner) {
      /* When the coord is a grid corner, add an extra duplicate per adjacent grid in all adjacent
       * faces to the edge. */
      num_duplicates += num_adjacent_faces;
    }
  }
  subdiv_ccg_neighbors_init(r_neighbors, num_adjacent_faces + 2, num_duplicates);

  const int point_index = adjacent_edge_point_index_from_coord(
      subdiv_ccg, coord, adjacent_edge_index);
  const int point_index_duplicate = adjacent_grid_corner_point_index_on_edge(subdiv_ccg,
                                                                             point_index);

  const int next_point_index = next_adjacent_edge_point_index(subdiv_ccg, point_index);
  const int prev_point_index = prev_adjacent_edge_point_index(subdiv_ccg, point_index);

  int duplicate_i = num_adjacent_faces;
  for (int i = 0; i < num_adjacent_faces; ++i) {
    const Span<SubdivCCGCoord> boundary_coords = adjacent_edge->boundary_coords[i];
    /* One step into the grid from the edge for each adjacent face. */
    SubdivCCGCoord grid_coord = boundary_coords[point_index];
    r_neighbors.coords[i + 2] = coord_step_inside_from_boundary(subdiv_ccg, grid_coord);

    if (grid_coord.grid_index == coord.grid_index) {
      /* Previous and next along the edge for the current grid. */
      r_neighbors.coords[0] = boundary_coords[prev_point_index];
      r_neighbors.coords[1] = boundary_coords[next_point_index];
    }
    else if (include_duplicates) {
      /* Same coordinate on neighboring grids if requested. */
      r_neighbors.coords[duplicate_i + 2] = grid_coord;
      duplicate_i++;
    }

    /* When it is a corner, add the duplicate of the adjacent grid in the same face. */
    if (include_duplicates && is_corner) {
      SubdivCCGCoord duplicate_corner_grid_coord = boundary_coords[point_index_duplicate];
      r_neighbors.coords[duplicate_i + 2] = duplicate_corner_grid_coord;
      duplicate_i++;
    }
  }
  BLI_assert(duplicate_i - num_adjacent_faces == num_duplicates);
}

/* The corner is at the middle of edge between faces. */
static void neighbor_coords_corner_edge_get(const SubdivCCG &subdiv_ccg,
                                            const SubdivCCGCoord &coord,
                                            const bool include_duplicates,
                                            SubdivCCGNeighbors &r_neighbors)
{
  neighbor_coords_edge_get(subdiv_ccg, coord, include_duplicates, r_neighbors);
}

/* Input coordinate is at one of 4 corners of its grid corners. */
static void neighbor_coords_corner_get(const SubdivCCG &subdiv_ccg,
                                       const SubdivCCGCoord &coord,
                                       const bool include_duplicates,
                                       SubdivCCGNeighbors &r_neighbors)
{
  if (coord.x == 0 && coord.y == 0) {
    neighbor_coords_corner_center_get(subdiv_ccg, coord, include_duplicates, r_neighbors);
  }
  else {
    const int grid_size_1 = subdiv_ccg.grid_size - 1;
    if (coord.x == grid_size_1 && coord.y == grid_size_1) {
      neighbor_coords_corner_vertex_get(subdiv_ccg, coord, include_duplicates, r_neighbors);
    }
    else {
      neighbor_coords_corner_edge_get(subdiv_ccg, coord, include_duplicates, r_neighbors);
    }
  }
}

/* Simple case of getting neighbors of a boundary coordinate: the input coordinate is at the
 * boundary between two grids of the same face and there is no need to check adjacency with
 * other faces. */
static void neighbor_coords_boundary_inner_get(const SubdivCCG &subdiv_ccg,
                                               const SubdivCCGCoord &coord,
                                               const bool include_duplicates,
                                               SubdivCCGNeighbors &r_neighbors)
{
  subdiv_ccg_neighbors_init(r_neighbors, 4, (include_duplicates) ? 1 : 0);

  if (coord.x == 0) {
    r_neighbors.coords[0] = coord_at_prev_row(subdiv_ccg, coord);
    r_neighbors.coords[1] = coord_at_next_row(subdiv_ccg, coord);
    r_neighbors.coords[2] = coord_at_next_col(subdiv_ccg, coord);

    r_neighbors.coords[3].grid_index = prev_grid_index_from_coord(subdiv_ccg, coord);
    r_neighbors.coords[3].x = coord.y;
    r_neighbors.coords[3].y = 1;

    if (include_duplicates) {
      r_neighbors.coords[4] = r_neighbors.coords[3];
      r_neighbors.coords[4].y = 0;
    }
  }
  else if (coord.y == 0) {
    r_neighbors.coords[0] = coord_at_prev_col(subdiv_ccg, coord);
    r_neighbors.coords[1] = coord_at_next_col(subdiv_ccg, coord);
    r_neighbors.coords[2] = coord_at_next_row(subdiv_ccg, coord);

    r_neighbors.coords[3].grid_index = next_grid_index_from_coord(subdiv_ccg, coord);
    r_neighbors.coords[3].x = 1;
    r_neighbors.coords[3].y = coord.x;

    if (include_duplicates) {
      r_neighbors.coords[4] = r_neighbors.coords[3];
      r_neighbors.coords[4].x = 0;
    }
  }
}

/* Input coordinate is on an edge between two faces. Need to check adjacency. */
static void neighbor_coords_boundary_outer_get(const SubdivCCG &subdiv_ccg,
                                               const SubdivCCGCoord &coord,
                                               const bool include_duplicates,
                                               SubdivCCGNeighbors &r_neighbors)
{
  neighbor_coords_edge_get(subdiv_ccg, coord, include_duplicates, r_neighbors);
}

/* Input coordinate is at one of 4 boundaries of its grid.
 * It could either be an inner boundary (which connects face center to the face edge) or could be
 * a part of coarse face edge. */
static void neighbor_coords_boundary_get(const SubdivCCG &subdiv_ccg,
                                         const SubdivCCGCoord &coord,
                                         const bool include_duplicates,
                                         SubdivCCGNeighbors &r_neighbors)
{
  if (is_inner_edge_grid_coordinate(subdiv_ccg, coord)) {
    neighbor_coords_boundary_inner_get(subdiv_ccg, coord, include_duplicates, r_neighbors);
  }
  else {
    neighbor_coords_boundary_outer_get(subdiv_ccg, coord, include_duplicates, r_neighbors);
  }
}

/* Input coordinate is inside of its grid, all the neighbors belong to the same grid. */
static void neighbor_coords_inner_get(const SubdivCCG &subdiv_ccg,
                                      const SubdivCCGCoord &coord,
                                      SubdivCCGNeighbors &r_neighbors)
{
  subdiv_ccg_neighbors_init(r_neighbors, 4, 0);

  r_neighbors.coords[0] = coord_at_prev_row(subdiv_ccg, coord);
  r_neighbors.coords[1] = coord_at_next_row(subdiv_ccg, coord);
  r_neighbors.coords[2] = coord_at_prev_col(subdiv_ccg, coord);
  r_neighbors.coords[3] = coord_at_next_col(subdiv_ccg, coord);
}

#endif

void BKE_subdiv_ccg_neighbor_coords_get(const SubdivCCG &subdiv_ccg,
                                        const SubdivCCGCoord &coord,
                                        const bool include_duplicates,
                                        SubdivCCGNeighbors &r_neighbors)
{
#ifdef WITH_OPENSUBDIV
  BLI_assert(coord.grid_index >= 0);
  BLI_assert(coord.grid_index < subdiv_ccg.grids_num);
  BLI_assert(coord.x >= 0);
  BLI_assert(coord.x < subdiv_ccg.grid_size);
  BLI_assert(coord.y >= 0);
  BLI_assert(coord.y < subdiv_ccg.grid_size);

  if (is_corner_grid_coord(subdiv_ccg, coord)) {
    neighbor_coords_corner_get(subdiv_ccg, coord, include_duplicates, r_neighbors);
  }
  else if (is_boundary_grid_coord(subdiv_ccg, coord)) {
    neighbor_coords_boundary_get(subdiv_ccg, coord, include_duplicates, r_neighbors);
  }
  else {
    neighbor_coords_inner_get(subdiv_ccg, coord, r_neighbors);
  }

#  ifndef NDEBUG
  for (const int i : r_neighbors.coords.index_range()) {
    BLI_assert(BKE_subdiv_ccg_check_coord_valid(subdiv_ccg, r_neighbors.coords[i]));
  }
#  endif
#else
  UNUSED_VARS(subdiv_ccg, coord, include_duplicates, r_neighbors);
#endif
}

static void adjacent_vertices_index_from_adjacent_edge(const SubdivCCG &subdiv_ccg,
                                                       const SubdivCCGCoord &coord,
                                                       const Span<int> corner_verts,
                                                       const OffsetIndices<int> faces,
                                                       int &r_v1,
                                                       int &r_v2)
{
  const int grid_size_1 = subdiv_ccg.grid_size - 1;
  const int face_index = BKE_subdiv_ccg_grid_to_face_index(subdiv_ccg, coord.grid_index);
  const IndexRange face = faces[face_index];
  r_v1 = corner_verts[coord.grid_index];

  const int corner = bke::mesh::face_find_corner_from_vert(face, corner_verts, r_v1);
  if (coord.x == grid_size_1) {
    const int next = bke::mesh::face_corner_next(face, corner);
    r_v2 = corner_verts[next];
  }
  if (coord.y == grid_size_1) {
    const int prev = bke::mesh::face_corner_prev(face, corner);
    r_v2 = corner_verts[prev];
  }
}

SubdivCCGAdjacencyType BKE_subdiv_ccg_coarse_mesh_adjacency_info_get(
    const SubdivCCG &subdiv_ccg,
    const SubdivCCGCoord &coord,
    const Span<int> corner_verts,
    const OffsetIndices<int> faces,
    int &r_v1,
    int &r_v2)
{

  const int grid_size_1 = subdiv_ccg.grid_size - 1;
  if (is_corner_grid_coord(subdiv_ccg, coord)) {
    if (coord.x == 0 && coord.y == 0) {
      /* Grid corner in the center of a face. */
      return SubdivCCGAdjacencyType::None;
    }
    if (coord.x == grid_size_1 && coord.y == grid_size_1) {
      /* Grid corner adjacent to a coarse mesh vertex. */
      r_v1 = r_v2 = corner_verts[coord.grid_index];
      return SubdivCCGAdjacencyType::Vertex;
    }
    /* Grid corner adjacent to the middle of a coarse mesh edge. */
    adjacent_vertices_index_from_adjacent_edge(subdiv_ccg, coord, corner_verts, faces, r_v1, r_v2);
    return SubdivCCGAdjacencyType::Edge;
  }

  if (is_boundary_grid_coord(subdiv_ccg, coord)) {
    if (!is_inner_edge_grid_coordinate(subdiv_ccg, coord)) {
      /* Grid boundary adjacent to a coarse mesh edge. */
      adjacent_vertices_index_from_adjacent_edge(
          subdiv_ccg, coord, corner_verts, faces, r_v1, r_v2);
      return SubdivCCGAdjacencyType::Edge;
    }
  }
  return SubdivCCGAdjacencyType::None;
}

bool BKE_subdiv_ccg_coord_is_mesh_boundary(const OffsetIndices<int> faces,
                                           const Span<int> corner_verts,
                                           const BitSpan boundary_verts,
                                           const Set<OrderedEdge> &boundary_edges,
                                           const SubdivCCG &subdiv_ccg,
                                           const SubdivCCGCoord coord)
{
  int v1, v2;
  const SubdivCCGAdjacencyType adjacency = BKE_subdiv_ccg_coarse_mesh_adjacency_info_get(
      subdiv_ccg, coord, corner_verts, faces, v1, v2);
  switch (adjacency) {
    case SubdivCCGAdjacencyType::Vertex:
      return boundary_verts[v1];
    case SubdivCCGAdjacencyType::Edge:
      return boundary_edges.contains(OrderedEdge(v1, v2));
    case SubdivCCGAdjacencyType::None:
      return false;
  }
  BLI_assert_unreachable();
  return false;
}

BitGroupVector<> &BKE_subdiv_ccg_grid_hidden_ensure(SubdivCCG &subdiv_ccg)
{
  if (subdiv_ccg.grid_hidden.is_empty()) {
    const int grid_area = subdiv_ccg.grid_area;
    subdiv_ccg.grid_hidden = BitGroupVector<>(subdiv_ccg.grids_num, grid_area, false);
  }
  return subdiv_ccg.grid_hidden;
}

void BKE_subdiv_ccg_grid_hidden_free(SubdivCCG &subdiv_ccg)
{
  subdiv_ccg.grid_hidden = {};
}

static void subdiv_ccg_coord_to_ptex_coord(const SubdivCCG &subdiv_ccg,
                                           const SubdivCCGCoord &coord,
                                           int &r_ptex_face_index,
                                           float &r_u,
                                           float &r_v)
{
  Subdiv *subdiv = subdiv_ccg.subdiv;

  const float grid_size = subdiv_ccg.grid_size;
  const float grid_size_1_inv = 1.0f / (grid_size - 1);

  const float grid_u = coord.x * grid_size_1_inv;
  const float grid_v = coord.y * grid_size_1_inv;

  const int face_index = BKE_subdiv_ccg_grid_to_face_index(subdiv_ccg, coord.grid_index);
  const OffsetIndices<int> faces = subdiv_ccg.faces;
  const IndexRange face = faces[face_index];
  const Span<int> face_ptex_offset = face_ptex_offset_get(subdiv);
  r_ptex_face_index = face_ptex_offset[face_index];

  const float corner = coord.grid_index - face.start();

  if (face.size() == 4) {
    rotate_grid_to_quad(corner, grid_u, grid_v, &r_u, &r_v);
  }
  else {
    r_ptex_face_index += corner;
    r_u = 1.0f - grid_v;
    r_v = 1.0f - grid_u;
  }
}

void BKE_subdiv_ccg_eval_limit_positions(const SubdivCCG &subdiv_ccg,
                                         const CCGKey &key,
                                         const int grid_index,
                                         const MutableSpan<float3> r_limit_positions)
{
  /* The grid's points in one batch (#eval_limit_points_and_derivatives). */
  Array<PatchPoint> points(key.grid_area);
  SubdivCCGCoord coord{};
  coord.grid_index = grid_index;
  for (const int y : IndexRange(key.grid_size)) {
    for (const int x : IndexRange(key.grid_size)) {
      const int i = CCG_grid_xy_to_index(key.grid_size, x, y);
      coord.x = x;
      coord.y = y;
      subdiv_ccg_coord_to_ptex_coord(subdiv_ccg, coord, points[i].ptex_face, points[i].u, points[i].v);
    }
  }
  Array<float3> dPdu(key.grid_area), dPdv(key.grid_area);
  /* As #eval_limit_point: no second try for degenerate derivatives. */
  eval_limit_points_and_derivatives(
      subdiv_ccg.subdiv, points, false, r_limit_positions, dPdu, dPdv);
}

/* -------------------------------------------------------------------- */
/** \name SHARiT: limit positions kept between strokes
 * \{ */

#ifdef WITH_APPLE_CROSSPLATFORM
/* Development switches (`mtl_ios_shader_stats.mm`). */
#include "BLI_sharit_dev_switch.hh"
#endif

struct SubdivCCGLimitCache {
  /** What the positions were made for (#bke::subdiv::eval_data_generation, the grids). */
  uint64_t generation = 0;
  int64_t verts_num = 0;
  int grid_area = 0;
  /** By vertex. Allocated without touching (the system maps pages as they are written: only
   * filled grids take memory). */
  float3 *positions = nullptr;
  /** By vertex: 1 where #positions holds the limit position (zeroed pages, mapped on demand). */
  uint8_t *filled = nullptr;
  /** By grid: how many of its vertices are filled (each grid is filled by one thread at a time). */
  Array<int> grid_filled;

  void free_data()
  {
    if (positions) {
      MEM_delete_void(static_cast<void *>(positions));
      positions = nullptr;
    }
    if (filled) {
      MEM_delete_void(static_cast<void *>(filled));
      filled = nullptr;
    }
    grid_filled = {};
    generation = 0;
    verts_num = 0;
    grid_area = 0;
  }
};

static std::mutex &limit_cache_registry_mutex()
{
  static std::mutex mutex;
  return mutex;
}
static Set<SubdivCCGLimitCache *> &limit_cache_registry()
{
  static Set<SubdivCCGLimitCache *> registry;
  return registry;
}

static void subdiv_ccg_limit_cache_destroy(SubdivCCGLimitCache *cache)
{
  if (cache == nullptr) {
    return;
  }
  {
    std::lock_guard lock(limit_cache_registry_mutex());
    limit_cache_registry().remove(cache);
  }
  cache->free_data();
}

SubdivCCG::~SubdivCCG()
{
  subdiv_ccg_limit_cache_destroy(this->limit_cache.get());
  this->limit_cache.reset();
  if (this->subdiv != nullptr) {
    free(this->subdiv);
  }
}

bool BKE_subdiv_ccg_limit_positions_enabled()
{
#ifdef WITH_APPLE_CROSSPLATFORM
  return !SHARIT_DEV_SWITCH("subdiv_nolimitcache_") && !SHARIT_DEV_SWITCH("gpu_sculpt_off_");
#else
  return true;
#endif
}

Span<float3> BKE_subdiv_ccg_limit_positions_begin(const SubdivCCG &subdiv_ccg)
{
  if (!BKE_subdiv_ccg_limit_positions_enabled()) {
    return {};
  }
  const uint64_t generation = bke::subdiv::eval_data_generation(subdiv_ccg.subdiv);
  if (generation == 0) {
    return {};
  }
  std::lock_guard lock(limit_cache_registry_mutex());
  if (!subdiv_ccg.limit_cache) {
    subdiv_ccg.limit_cache = std::make_unique<SubdivCCGLimitCache>();
    limit_cache_registry().add(subdiv_ccg.limit_cache.get());
  }
  SubdivCCGLimitCache &cache = *subdiv_ccg.limit_cache;
  const int64_t verts_num = subdiv_ccg.positions.size();
  if (cache.positions == nullptr || cache.generation != generation ||
      cache.verts_num != verts_num || cache.grid_area != subdiv_ccg.grid_area)
  {
    cache.free_data();
    cache.positions = static_cast<float3 *>(
        MEM_new_array_uninitialized(size_t(verts_num), sizeof(float3), __func__));
    cache.filled = static_cast<uint8_t *>(
        MEM_new_array_zeroed(size_t(verts_num), sizeof(uint8_t), __func__));
    if (cache.positions == nullptr || cache.filled == nullptr) {
      cache.free_data();
      return {};
    }
    cache.grid_filled = Array<int>(subdiv_ccg.grids_num, 0);
    cache.generation = generation;
    cache.verts_num = verts_num;
    cache.grid_area = subdiv_ccg.grid_area;
  }
  return Span<float3>(cache.positions, verts_num);
}

void BKE_subdiv_ccg_limit_positions_fill(const SubdivCCG &subdiv_ccg,
                                         const int grid_index,
                                         const Span<int> grid_verts)
{
  SubdivCCGLimitCache &cache = *subdiv_ccg.limit_cache;
  BLI_assert(cache.positions != nullptr);
  const int grid_area = cache.grid_area;
  if (cache.grid_filled[grid_index] == grid_area) {
    return;
  }
  const int64_t start = int64_t(grid_index) * grid_area;
  Vector<int> todo;
  auto consider = [&](const int i) {
    if (cache.filled[start + i] == 0) {
      todo.append(i);
    }
  };
  if (grid_verts.is_empty()) {
    for (const int i : IndexRange(grid_area)) {
      consider(i);
    }
  }
  else {
    for (const int i : grid_verts) {
      consider(i);
    }
  }
  if (todo.is_empty()) {
    return;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  Array<bke::subdiv::PatchPoint> points(todo.size());
  SubdivCCGCoord coord{};
  coord.grid_index = grid_index;
  for (const int64_t k : todo.index_range()) {
    coord.x = todo[k] % key.grid_size;
    coord.y = todo[k] / key.grid_size;
    subdiv_ccg_coord_to_ptex_coord(
        subdiv_ccg, coord, points[k].ptex_face, points[k].u, points[k].v);
  }
  Array<float3> values(todo.size());
  /* Each point's value as #BKE_subdiv_ccg_eval_limit_positions gets it (one batch a grid). */
  bke::subdiv::eval_limit_points_as_batch(subdiv_ccg.subdiv, points, grid_area, values);
  for (const int64_t k : todo.index_range()) {
    cache.positions[start + todo[k]] = values[k];
    cache.filled[start + todo[k]] = 1;
  }
  cache.grid_filled[grid_index] += int(todo.size());
}

void BKE_subdiv_ccg_limit_positions_free(const SubdivCCG &subdiv_ccg)
{
  if (subdiv_ccg.limit_cache) {
    std::lock_guard lock(limit_cache_registry_mutex());
    subdiv_ccg.limit_cache->free_data();
  }
}

void BKE_subdiv_ccg_limit_positions_free_all()
{
  std::lock_guard lock(limit_cache_registry_mutex());
  for (SubdivCCGLimitCache *cache : limit_cache_registry()) {
    cache->free_data();
  }
}

int64_t BKE_subdiv_ccg_limit_positions_memory()
{
  std::lock_guard lock(limit_cache_registry_mutex());
  int64_t bytes = 0;
  for (const SubdivCCGLimitCache *cache : limit_cache_registry()) {
    for (const int filled : cache->grid_filled) {
      bytes += int64_t(filled) * int64_t(sizeof(float3) + 1);
    }
  }
  return bytes;
}

/** \} */

/** \} */

}  // namespace blender

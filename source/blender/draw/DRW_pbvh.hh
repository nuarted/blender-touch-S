/* SPDX-FileCopyrightText: 2022 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 */

#pragma once

#include <optional>

#include <variant>

#include "BLI_index_mask_fwd.hh"
#include "BLI_string_ref.hh"
#include "BLI_vector.hh"

#include "BKE_paint_bvh.hh"

#include "DNA_customdata_types.h"

namespace blender {

namespace gpu {
class Batch;
class IndexBuf;
class VertBuf;
}  // namespace gpu
struct Object;
namespace bke {
enum class AttrDomain : int8_t;
namespace pbvh {
class Node;
class DrawCache;
class Tree;
}  // namespace pbvh
}  // namespace bke

namespace draw::pbvh {

using GenericRequest = std::string;

enum class CustomRequest : int8_t {
  Position,
  Normal,
  Mask,
  FaceSet,
};

using AttributeRequest = std::variant<CustomRequest, GenericRequest>;

struct ViewportRequest {
  Vector<AttributeRequest> attributes;
  bool use_coarse_grids;
  /**
   * iPad: the engine takes flat normals from derivatives (`pbvh_grids_flat_from_derivatives`),
   * so a flat shaded mesh may be drawn with shared vertices. False for engines that read the
   * normals (EEVEE).
   */
  bool flat_from_derivatives = true;
  friend bool operator==(const ViewportRequest &a, const ViewportRequest &b) = default;
  uint64_t hash() const;
};

/**
 * SHARiT (F3, "Redraw only what changed"): what the tags changed in a tree's draw data since
 * SHARiT's frame last asked (#DrawCache::sharit_changes_take), other than moved positions (those
 * come with their own boxes, `BKE_sharit_damage.hh`). Recorded in SHARiT's interface only.
 */
struct SharitChanges {
  /** The draw cache's identity (0: none): another one means everything is new. */
  uint64_t cache_id = 0;
  /** Changes that aren't bounded (visibility, topology). */
  bool all = false;
  /** Positions were tagged (their boxes come from `BKE_sharit_damage.hh`; tagged positions
   * without a box there count as everything). */
  bool positions = false;
  /** Object space: around the nodes whose masks, face sets or attributes were tagged. */
  std::optional<Bounds<float3>> bounds;
};

class DrawCache : public bke::pbvh::DrawCache {
 public:
  ~DrawCache() override = default;
  /** SHARiT (F3): see #SharitChanges; clears what it returns. Main thread. */
  virtual SharitChanges sharit_changes_take(const bke::pbvh::Tree & /*pbvh*/)
  {
    return {};
  }
  /**
   * Recalculate and copy data as necessary to prepare batches for drawing triangles for a
   * specific combination of attributes.
   */
  virtual Span<gpu::Batch *> ensure_tris_batches(const Object &object,
                                                 const ViewportRequest &request,
                                                 const IndexMask &nodes_to_update) = 0;
  /**
   * Recalculate and copy data as necessary to prepare batches for drawing wireframe geometry for a
   * specific combination of attributes.
   */
  virtual Span<gpu::Batch *> ensure_lines_batches(const Object &object,
                                                  const ViewportRequest &request,
                                                  const IndexMask &nodes_to_update) = 0;

  /**
   * #ensure_tris_batches with a level of detail per multires node: visible nodes whose quads are
   * much smaller than a pixel get the coarse batches (one level down, sharing the vertex data).
   * \param node_quad_pixels: each visible node's on-screen quad edge in pixels, indexed by node.
   * \return a batch for each node, indexed by node.
   */
  virtual Vector<gpu::Batch *> ensure_tris_batches_lod(const Object &object,
                                                       const ViewportRequest &request,
                                                       const IndexMask &nodes_to_update,
                                                       const IndexMask &visible_nodes,
                                                       Span<float> node_quad_pixels) = 0;

  /**
   * Return the material index for each node (all faces in a node should have the same material
   * index, as ensured by the BVH building process).
   */
  virtual Span<int> ensure_material_indices(const Object &object) = 0;

  /**
   * Leave out nodes whose triangles all face away from the eye (#ensure_merged_tris_batches). The
   * caller only asks when back faces can't show: opaque solid shading without X-ray or clipping
   * regions, the near plane clear of the object, positive scale, one view.
   */
  struct BackfaceCull {
    /** Object space: the eye (perspective), or the view direction into the scene (ortho). */
    float3 eye_or_dir;
    bool ortho;
    /** A stroke is in progress: moved nodes keep their old cones until it ends (drawn). */
    bool painting;
  };

  /** A draw covering several nodes (#ensure_merged_tris_batches). */
  struct MergedBatch {
    gpu::Batch *batch;
    int material_index;
    /** The first node drawn (for the BVH debug colors). */
    int first_node;
    /**
     * Dense meshes with face sets: one packed RGBA8 color per triangle of the shared index buffer,
     * and this draw's first triangle in it (`gl_PrimitiveID` counts from there). Null otherwise.
     */
    gpu::StorageBuf *face_set_tri_colors = nullptr;
    int first_tri = 0;
    /**
     * SHARiT (F6): when the sculpt renderer asks (#sharit_sculpt_wire_edges_set), each triangle's
     * face-edge bits, 10 triangles a word, read from `first_tri` on. Null otherwise.
     */
    gpu::StorageBuf *wire_edge_tris = nullptr;
    /**
     * Dense meshes with both flat and smooth faces: this draw's triangles are all flat (the
     * engine takes their normals from derivatives) or all smooth.
     */
    bool flat_normals = false;
    /**
     * Dense meshes with a face-domain color (Workbench's attribute color): one color per triangle
     * of the shared index buffer (`float4`, linear), read from `first_tri` on. Null otherwise.
     */
    gpu::StorageBuf *face_colors = nullptr;
    /**
     * Dense meshes with both flat and smooth faces, flat part (#flat_normals): each triangle's
     * face normal (`float4`, object space, as the vertex fetch reads the per-node buffers'), read
     * from `first_normal_tri` on. Null otherwise (then derivatives).
     */
    gpu::VertBuf *face_normals = nullptr;
    int first_normal_tri = 0;
    /**
     * Dense meshes with corner attributes (UVs, corner colors): the draw is indexed by face
     * corner and its vertex buffers hold only the corner attributes. The engine's vertex shader
     * reads the corner's vertex from `pull_corner_verts` (`int` per corner) and its position and
     * normal from `pull_positions` / `pull_normals` (3 floats per vertex), bound as storage
     * buffers. Null otherwise.
     */
    gpu::VertBuf *pull_corner_verts = nullptr;
    gpu::VertBuf *pull_positions = nullptr;
    gpu::VertBuf *pull_normals = nullptr;
  };
  /**
   * iPad, dense meshes drawn directly: the visible nodes' triangles as a few draws, one per run
   * of nodes next to each other in one shared index buffer with the same material, instead of one
   * draw per node. Nothing (no value) where it doesn't apply; then use #ensure_tris_batches.
   */
  virtual std::optional<Vector<MergedBatch>> ensure_merged_tris_batches(
      const Object & /*object*/,
      const ViewportRequest & /*request*/,
      const IndexMask & /*visible_nodes*/,
      const std::optional<BackfaceCull> & /*cull*/,
      /* SHARiT (F4), while the view moves: each node's object-space units per pixel at its center
       * (indexed by node); nodes whose triangles are far below a pixel get the coarse level.
       * Empty: full detail. */
      Span<float> /*node_units_per_pixel*/ = {})
  {
    return std::nullopt;
  }

  /**
   * iPad, multires: `node_batches` (indexed by node) without the grids whose triangles all face
   * away from the eye (a node's batch, or ranges of it for some of its grids). Nothing (no value)
   * where culling doesn't apply; then draw `node_batches` as they are.
   */
  virtual std::optional<Vector<MergedBatch>> cull_grids(const Object & /*object*/,
                                                        Span<gpu::Batch *> /*node_batches*/,
                                                        const IndexMask & /*visible_nodes*/,
                                                        const BackfaceCull & /*cull*/)
  {
    return std::nullopt;
  }
};

DrawCache &ensure_draw_data(std::unique_ptr<bke::pbvh::DrawCache> &ptr);

}  // namespace draw::pbvh
}  // namespace blender

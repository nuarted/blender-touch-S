/* SPDX-FileCopyrightText: 2024 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * bke::pbvh::Tree drawing.
 * Embeds GPU meshes inside of bke::pbvh::Tree nodes, used by mesh sculpt mode.
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include "BLI_string.hh"
#include "MEM_guardedalloc.h"
#include "BLI_enumerable_thread_specific.hh"
#include "BLI_map.hh"
#include "BLI_math_geom_c.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_utildefines.hh"
#include "BLI_vector.hh"
#include "BLI_time.hh"

#include "DNA_object_types.h"
#include "DNA_userdef_types.h"

#include "BKE_attribute.hh"
#include "BKE_attribute_legacy_convert.hh"
#include "BKE_attribute_math.hh"
#include "BKE_customdata.hh"
#include "BKE_idprop.hh"
#include "BKE_mesh.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_sculpt_timing.hh"
#include "BKE_subdiv_ccg.hh"
#include "BKE_subdiv_eval.hh"

#include "DEG_depsgraph_query.hh"

#include "GPU_attribute_convert.hh"
#include "GPU_batch.hh"
#include "GPU_storage_buffer.hh"

#include "DRW_engine.hh"
#include "DRW_pbvh.hh"
#include "draw_sculpt.hh"
#include "sharit_dense_lod.hh"
#include "sharit_view_motion.hh"
#include "DRW_render.hh"

#include "PRF_profile.hh"

#include "attribute_convert.hh"
#include "bmesh.hh"

#include <array>
#include <atomic>
#include <cstring>
#include <functional>

#ifdef WITH_APPLE_CROSSPLATFORM
/* Development switches (`mtl_ios_shader_stats.mm`). */
#include "BLI_sharit_dev_switch.hh"
/* Development latency log (`GHOST_SystemIOS.mm`): a sculpt step changed what's drawn. */
extern "C" void GHOST_iosLatencyStep();
#endif

namespace blender {

template<> struct DefaultHash<draw::pbvh::AttributeRequest> {
  uint64_t operator()(const draw::pbvh::AttributeRequest &value) const
  {
    using namespace draw::pbvh;
    if (const CustomRequest *request_type = std::get_if<CustomRequest>(&value)) {
      return get_default_hash(*request_type);
    }
    const GenericRequest &attr = std::get<GenericRequest>(value);
    return get_default_hash(attr);
  }
};

namespace draw::pbvh {

uint64_t ViewportRequest::hash() const
{
  return get_default_hash(attributes, use_coarse_grids, flat_from_derivatives);
}

/**
 * Tests (iPad): the mesh's face set color seed comes from the clock, so every run draws other
 * face set colors. While the switch `fs_seed_prop_` is on, the custom property
 * `mesh["sharit_fs_seed"]` (an integer) gives the seed instead, for both draw paths.
 */
static int face_set_color_seed(const Mesh &mesh)
{
  if (SHARIT_DEV_SWITCH("fs_seed_prop_") && mesh.id.properties) {
    if (const IDProperty *prop = IDP_GetPropertyTypeFromGroup(
            mesh.id.properties, "sharit_fs_seed", IDP_INT))
    {
      return IDP_int_get(prop);
    }
  }
  return mesh.face_sets_color_seed;
}

/**
 * Because many sculpt mode operations skip tagging dependency graph for reevaluation for
 * performance reasons, the relevant data must be retrieved directly from the original mesh rather
 * than the evaluated copy.
 */
struct OrigMeshData {
  StringRef active_color;
  StringRef default_color;
  VectorSet<StringRef> uv_map_names;
  StringRef active_uv_map;
  StringRef default_uv_map;
  int face_set_default;
  int face_set_seed;
  bke::AttributeAccessor attributes;
  OrigMeshData(const Mesh &mesh)
      : active_color(mesh.active_color_attribute),
        default_color(mesh.default_color_attribute),
        active_uv_map(mesh.active_uv_map_name()),
        default_uv_map(mesh.default_uv_map_name()),
        face_set_default(mesh.face_sets_color_default),
        face_set_seed(face_set_color_seed(mesh)),
        attributes(mesh.attributes())
  {
    uv_map_names.add_multiple(mesh.uv_map_names().as_span().cast<StringRef>());
  }
};

/**
 * iPad, dense meshes: whether the faces are all smooth, all flat or both (`r_sharp` then gets
 * their `sharp_face` array); a virtual `sharp_face` array that isn't one value is unsupported.
 */
enum class MeshShading { Smooth, Flat, Mixed, Unsupported };
static MeshShading mesh_shading(const bke::AttributeAccessor &attributes,
                                Span<bool> *r_sharp = nullptr);

/**
 * Stores the data necessary to draw the PBVH geometry. A separate `*Impl` class is used to hide
 * implementation details from the public header.
 */
class DrawCacheImpl : public DrawCache {
  struct AttributeData {
    /** A vertex buffer for each BVH node. If null, the draw data for the node must be created. */
    Vector<gpu::VertBufPtr> vbos;
    /**
     * A separate "dirty" bit per node. We track the dirty value separately from deleting the VBO
     * for a node in order to avoid recreating batches with new VBOs. It's also a necessary
     * addition to the flags stored in the PBVH which are cleared after it's used for drawing
     * (those aren't sufficient when multiple viewports are drawing with the same PBVH but request
     * different sets of attributes).
     */
    BitVector<> dirty_nodes;
    /**
     * Multires: dirty nodes whose positions changed in some 8x8 tiles only (grid by grid, tiles
     * row by row): only those rows are uploaded again. A dirty node without an entry is
     * extracted whole.
     */
    Map<int, BitVector<>> moved_tiles;
    /** Nodes left dirty on purpose this redraw (iPad derived flat normals, see `skip_normals`). */
    Vector<int> deferred_nodes;
    /**
     * Mark attribute values dirty for specific nodes. The next time the attribute is requested,
     * the values will be extracted again.
     */
    void tag_dirty(const IndexMask &node_mask);
  };

  /** Used to determine whether to use indexed VBO layouts for multires grids. */
  BitVector<> use_flat_layout_;
  /** The material index for each node. */
  Array<int> material_indices_;

  /** Index buffers for wireframe geometry for each node. */
  Vector<gpu::IndexBufPtr> lines_ibos_;
  /** Index buffers for coarse "fast navigate" wireframe geometry for each node. */
  Vector<gpu::IndexBufPtr> lines_ibos_coarse_;
  /** Index buffers for triangles for each node, only used for grids. */
  Vector<gpu::IndexBufPtr> tris_ibos_;
  /** Index buffers for coarse "fast navigate" triangles for each node, only used for grids. */
  Vector<gpu::IndexBufPtr> tris_ibos_coarse_;
  /**
   * GPU data and per-node dirty status for all requested attributes.
   * \note Currently we do not remove "stale" attributes that haven't been requested in a while.
   */
  Map<AttributeRequest, AttributeData> attribute_vbos_;

  /** Batches for drawing wireframe geometry. */
  Vector<gpu::Batch *> lines_batches_;
  /** Batches for drawing coarse "fast navigate" wireframe geometry. */
  Vector<gpu::Batch *> lines_batches_coarse_;
  /**
   * Batches for drawing triangles, stored separately for each combination of attributes and
   * coarse-ness. Different viewports might request different sets of attributes, and we don't want
   * to recreate the batches on every redraw.
   */
  Map<ViewportRequest, Vector<gpu::Batch *>> tris_batches_;

  /**
   * Which nodes (might) have a different number of visible faces.
   *
   * \note Theoretically the dirty tag is redundant with checking for a different number of visible
   * triangles in the PBVH node on every redraw. We could do that too, but it's simpler overall to
   * just tag the node whenever there is such a topology change, and for now there is no real
   * downside.
   */
  BitVector<> dirty_topology_;

  /** Nodes drawn coarse by #ensure_tris_batches_lod last time (for its hysteresis). */
  BitVector<> lod_coarse_;

  /**
   * Direct drawing (iPad): the vertex buffers are the sculpted arrays themselves (multires grid
   * positions, normals and masks; mesh positions, vertex normals and mask), read by the GPU in
   * place, with index buffers per node holding indices into the whole array. Nothing is extracted
   * or uploaded when the arrays change. Requests it can't serve (face sets, colors, UVs, mixed flat
   * and smooth shading) use the per-node buffers above, which stay as they were.
   */
  struct DirectArray {
    const void *data = nullptr;
    int64_t len = 0;
    gpu::VertBufPtr vbo;
  };
  DirectArray direct_positions_;
  DirectArray direct_normals_;
  /**
   * SHARiT (orbit, measurement `direct_packed_normals_`, off by default): dense meshes' normals as
   * a packed 10-10-10 copy instead of the wrapped float3 array (a third of the bytes a vertex
   * fetches for its normal), refilled whole after positions change (#tag_positions_changed).
   * Measurement only: refilling every normal on each dab is fine off by default; on by default it
   * would refill only the changed nodes' vertices, and 10-10-10 normals change pixels.
   */
  gpu::VertBufPtr direct_packed_normals_;
  bool direct_packed_normals_dirty_ = true;
  DirectArray direct_masks_;
  DirectArray direct_face_sets_;
  /**
   * Dense meshes: point domain attributes (colors). The attribute array itself where its values
   * are the vertex buffer's (float colors, 2D/3D/4D vectors); else the converted values (byte
   * colors to 16-bit linear, as #AttributeConverter), redone for the nodes tagged changed.
   */
  struct DirectGeneric {
    DirectArray array;
    /** The attribute type and alias flags the vertex buffer's format was made for. */
    std::string key;
    Array<float4> storage;
    const void *src = nullptr;
    BitVector<> dirty;
  };
  Map<std::string, std::unique_ptr<DirectGeneric>> direct_generic_;
  /**
   * Overlay values the arrays don't hold, per vertex: face set colors of multires grids (one color
   * per grid, exact), white where there are no face sets, zero where there's no mask.
   */
  Array<uchar4> direct_face_set_colors_;
  Array<float> direct_zero_masks_;
  /** Multires nodes whose face set colors must be filled again. */
  BitVector<> direct_face_sets_dirty_;
  /** The GPU backend can't wrap memory: never try again. */
  bool direct_unsupported_ = false;
  /** The vertex count the direct index buffers were made for. */
  int64_t direct_verts_num_ = 0;
  Vector<gpu::IndexBufPtr> direct_tris_ibos_;
  Vector<gpu::IndexBufPtr> direct_tris_ibos_coarse_;
  Vector<gpu::IndexBufPtr> direct_lines_ibos_;
  Vector<gpu::IndexBufPtr> direct_lines_ibos_coarse_;
  Map<ViewportRequest, Vector<gpu::Batch *>> direct_tris_batches_;
  Vector<gpu::Batch *> direct_lines_batches_;
  Vector<gpu::Batch *> direct_lines_batches_coarse_;
  /**
   * Dense meshes, direct drawing: all nodes' visible triangles in one index buffer, node after
   * node; the nodes' own index buffers (#direct_tris_ibos_) are ranges of it, and
   * #ensure_merged_tris_batches draws runs of neighboring visible nodes as one range.
   */
  gpu::IndexBufPtr direct_mesh_tris_;
  /** Each node's first index in #direct_mesh_tris_, and the total at the end. */
  Array<int64_t> direct_mesh_tri_offsets_;
  /**
   * Dense meshes with both flat and smooth faces: #direct_mesh_tris_ holds all nodes' smooth
   * triangles, then all nodes' flat ones (2 parts; else 1). Node `i`'s part `p` starts at
   * `direct_mesh_tri_offsets_[p * nodes_num + i]`. The flat part's draws take their normals from
   * derivatives (#MergedBatch::flat_normals).
   */
  int direct_mesh_parts_ = 1;
  /** The `sharp_face` array the parts were made for. */
  const void *direct_mesh_sharp_key_ = nullptr;
  /**
   * Dense meshes with corner attributes (UVs, corner colors; on by default, the dev switch
   * `direct_corner_attrs_off_` is the control): the triangles of #direct_mesh_tris_ in the same
   * order (so the same offsets and per-triangle buffers), as face corners instead of vertices. A
   * corner's attribute comes from a vertex buffer; the vertex shader pulls its position and normal
   * through #direct_corner_verts_ from the sculpted arrays (#MergedBatch::pull_positions). Nothing
   * is extracted per stroke.
   */
  gpu::IndexBufPtr direct_corner_tris_;
  /** The mesh's corner vertex array, read by the GPU in place. */
  DirectArray direct_corner_verts_;
  /**
   * Dense meshes, a face-domain color (Workbench's attribute color): one linear `float4` per
   * triangle of #direct_mesh_tris_, the value the per-node buffers give the face's corners.
   */
  struct DirectFaceColors {
    std::string name;
    const void *src = nullptr;
    int64_t tris = 0;
    bool dirty = true;
    gpu::StorageBuf *buf = nullptr;
  };
  DirectFaceColors direct_face_colors_;
  /**
   * Dense meshes with both flat and smooth faces (2 parts): each flat-part triangle's face normal
   * (`float4`, object space): the value the per-node buffers' `short4` normal gives the vertex
   * fetch. Index 0 is the flat part's first triangle. Page-aligned memory the GPU reads in place
   * (#DirectArray). Before drawing, only the nodes whose positions changed are rewritten.
   */
  struct DirectFaceNormals {
    float4 *data = nullptr;
    int64_t capacity = 0;
    int64_t tris = -1;
    bool all_dirty = true;
    BitVector<> dirty_nodes;
    DirectArray array;
  };
  DirectFaceNormals direct_face_normals_;
  struct MergedEntry {
    gpu::IndexBufPtr ibo;
    gpu::Batch *batch = nullptr;
    int64_t last_use = 0;
  };
  /** Batches for runs of nodes (key: first index << 32 | index count), per request. */
  Map<ViewportRequest, Map<uint64_t, MergedEntry>> direct_merged_;
  int64_t direct_merged_calls_ = 0;
  /**
   * Back-face culling of dense mesh nodes. Only for a closed mesh (every edge between two faces
   * in opposite directions, nothing hidden) with outward faces (positive volume): from outside it,
   * every back face is behind a front face, so leaving out all-back-facing nodes changes no pixel.
   */
  bool direct_mesh_closed_ = false;
  /** Per node: the triangles' normals within `angle` of `axis` (cos <= 0: never culled), and a
   * sphere around them. */
  struct NodeCone {
    float3 axis;
    float cos_angle = -1.0f;
    float sin_angle = 0.0f;
    float3 center;
    float radius = 0.0f;
  };
  Array<NodeCone> direct_cones_;
  /** Every triangle in the cone strictly faces away from the eye. */
  static bool cone_all_back(const NodeCone &cone, const BackfaceCull &cull)
  {
    if (cone.cos_angle <= 0.0f) {
      return false;
    }
    /* Every triangle point p and unit normal n: dot(n, p - eye) >= |d| cos(phi + angle) - r,
     * with d from the eye to the sphere's center and phi the angle between d and the axis. */
    float cos_phi;
    float dist = 1.0f;
    if (cull.ortho) {
      cos_phi = math::dot(cone.axis, cull.eye_or_dir);
    }
    else {
      const float3 d = cone.center - cull.eye_or_dir;
      dist = math::length(d);
      if (dist <= cone.radius) {
        return false;
      }
      cos_phi = math::dot(cone.axis, d) / dist;
    }
    const float sin_phi = std::sqrt(std::max(0.0f, 1.0f - cos_phi * cos_phi));
    const float cos_sum = cos_phi * cone.cos_angle - sin_phi * cone.sin_angle;
    return cull.ortho ? cos_sum > 1e-4f :
                        (cos_sum > 0.0f && dist * cos_sum > cone.radius * 1.0001f + dist * 1e-6f);
  }

  /**
   * Back-face culling of multires grids (#cull_grids): a cone per grid around the normals of the
   * triangles it's drawn with at full detail and one level coarser (LOD / navigation), the base
   * mesh closed and outward, nothing hidden. Moved grids are never culled until their cone is
   * made again (when no stroke is in progress).
   */
  Array<NodeCone> grid_cones_;
  /** Nodes moved since (tagged), then per grid: cones to make again. */
  BitVector<> grid_cones_dirty_;
  BitVector<> grid_cones_dirty_grids_;
  /** When positions last changed, and the cone-making time spent in the current 8 ms window. */
  double grid_cones_last_tag_ = 0.0;
  double grid_cones_window_start_ = 0.0;
  double grid_cones_window_used_ = 0.0;
  /** -1: not known yet. */
  int grids_closed_ = -1;
  struct GridRangeBatch {
    gpu::IndexBufPtr ibo;
    gpu::Batch *batch = nullptr;
    int64_t last_use = 0;
  };
  /** Batches drawing some grids of a node's batch (its index buffer's range). */
  Map<std::pair<uintptr_t, uint64_t>, GridRangeBatch> grid_range_batches_;
  int64_t grid_cull_calls_ = 0;
  void free_grid_range_batches();
  void calc_grid_cones(const Object &object, const IndexMask &grids);
  /**
   * Dense meshes with face sets, merged draws: the overlay color of each triangle of
   * #direct_mesh_tris_ (packed RGBA8), and the same on the GPU. Made again when face sets change.
   */
  Array<uint32_t> direct_fset_tri_colors_;
  /**
   * SHARiT (F4), dense meshes while the view moves: each node's coarse triangles over the same
   * vertices (#sharit_dense_lod_build), all levels and nodes in one buffer, made on first use and
   * freed with #direct_mesh_tris_. Each node's level last time (0: full detail), for the
   * hysteresis.
   */
  gpu::IndexBufPtr direct_mesh_tris_lod_;
  Array<int64_t> direct_mesh_tri_offsets_lod_;
  Array<float> direct_node_mean_edge_;
  Array<uint8_t> dense_lod_level_;
  int64_t dense_lod_log_calls_ = 0;
  /** #direct_mesh_tris_lod_ up to date for the current #direct_mesh_tris_ (one part only). */
  bool ensure_dense_lod(const Object &object, const OrigMeshData &orig_mesh_data);
  gpu::StorageBuf *direct_fset_tri_buf_ = nullptr;
  bool direct_fset_tris_dirty_ = true;
  /**
   * SHARiT (F6, the sculpt renderer's wires on dense meshes with triangles or n-gons): per triangle
   * of the shared index buffer, which of its three edges are faces' edges (bit k: the edge across
   * from its vertex k), 10 triangles a word, in the same order as #direct_fset_tri_buf_. Made only
   * when asked (#sharit_sculpt_wire_edges_wanted); about 0.4 bytes a triangle.
   */
  int64_t direct_wire_tri_words_ = 0;
  gpu::StorageBuf *direct_wire_tri_buf_ = nullptr;
  bool direct_wire_tris_dirty_ = true;
  int2 direct_fset_tris_seed_default_ = int2(0);
  /** Nodes moved since their cone was made: never culled until it's made again. */
  BitVector<> direct_cones_dirty_;
  /** SHARiT (redraw after undo): the last draw left the dirty cones for this one (at most one
   * draw in a row does). */
  bool direct_cones_deferred_ = false;
  /** In which viewport draw it did (#sharit_viewport_draw_count: other calls of that draw leave
   * them too). */
  uint64_t direct_cones_deferred_draw_ = 0;

 public:
  ~DrawCacheImpl() override;

  /**
   * SHARiT (F3, #SharitChanges): nodes whose masks, face sets or attributes were tagged since
   * SHARiT's frame last asked, and whether visibility or topology were. Recorded in SHARiT's
   * interface only (#sharit_tag).
   */
  BitVector<> sharit_tagged_;
  bool sharit_tagged_all_ = false;
  bool sharit_tagged_positions_ = false;
  uint64_t sharit_id_ = 0;
  void sharit_tag(const IndexMask &node_mask, bool all);
  void sharit_tag_positions();
  SharitChanges sharit_changes_take(const bke::pbvh::Tree &pbvh) override;

  void tag_positions_changed(const IndexMask &node_mask) override;
  void tag_positions_changed_in_tiles(const IndexMask &node_mask,
                                      const Map<int, BitVector<>> &node_tiles) override;
  void tag_visibility_changed(const IndexMask &node_mask) override;
  void tag_topology_changed(const IndexMask &node_mask) override;
  void tag_face_sets_changed(const IndexMask &node_mask) override;
  void tag_masks_changed(const IndexMask &node_mask) override;
  void tag_attribute_changed(const IndexMask &node_mask, StringRef attribute_name) override;

  Span<gpu::Batch *> ensure_tris_batches(const Object &object,
                                         const ViewportRequest &request,
                                         const IndexMask &nodes_to_update) override;

  Span<gpu::Batch *> ensure_lines_batches(const Object &object,
                                          const ViewportRequest &request,
                                          const IndexMask &nodes_to_update) override;

  Vector<gpu::Batch *> ensure_tris_batches_lod(const Object &object,
                                               const ViewportRequest &request,
                                               const IndexMask &nodes_to_update,
                                               const IndexMask &visible_nodes,
                                               Span<float> node_quad_pixels) override;

  Span<int> ensure_material_indices(const Object &object) override;

  std::optional<Vector<MergedBatch>> ensure_merged_tris_batches(
      const Object &object,
      const ViewportRequest &request,
      const IndexMask &visible_nodes,
      const std::optional<BackfaceCull> &cull,
      Span<float> node_units_per_pixel) override;

  std::optional<Vector<MergedBatch>> cull_grids(const Object &object,
                                                Span<gpu::Batch *> node_batches,
                                                const IndexMask &visible_nodes,
                                                const BackfaceCull &cull) override;

 private:
  /** Frees the dense mesh's shared triangle index buffer and everything drawing from it. */
  void free_direct_mesh_tris();
  /** #direct_fset_tri_colors_ up to date; the GPU buffer (null without face sets). */
  gpu::StorageBuf *ensure_direct_wire_edge_tris(const Object &object,
                                               const OrigMeshData &orig_mesh_data);
  gpu::StorageBuf *ensure_direct_face_set_tris(const Object &object,
                                               const OrigMeshData &orig_mesh_data);
  /** The cones of `node_mask` from the current positions. */
  void calc_direct_cones(const Object &object, const IndexMask &node_mask);
  /**
   * Free all GPU data for nodes with a changed visible triangle count. The next time the data is
   * requested it will be rebuilt.
   */
  void free_nodes_with_changed_topology(const bke::pbvh::Tree &pbvh);

  BitSpan ensure_use_flat_layout(const Object &object, const OrigMeshData &orig_mesh_data);

  Span<gpu::VertBufPtr> ensure_attribute_data(const Object &object,
                                              const OrigMeshData &orig_mesh_data,
                                              const AttributeRequest &attr,
                                              const IndexMask &node_mask);

  Span<gpu::IndexBufPtr> ensure_tri_indices(const Object &object,
                                            const OrigMeshData &orig_mesh_data,
                                            const IndexMask &node_mask,
                                            bool coarse);

  Span<gpu::IndexBufPtr> ensure_lines_indices(const Object &object,
                                              const OrigMeshData &orig_mesh_data,
                                              const IndexMask &node_mask,
                                              bool coarse);

  /**
   * The vertex buffers for `attributes` in direct drawing (in their order), wrapping the arrays as
   * they are now; empty when the request or object can't be drawn directly.
   */
  Vector<gpu::VertBuf *> ensure_direct_vbos(const Object &object,
                                            const OrigMeshData &orig_mesh_data,
                                            Span<AttributeRequest> attributes,
                                            bool flat_from_derivatives,
                                            bool merged = false,
                                            bool lines = false);
  gpu::VertBuf *ensure_direct_generic(const Object &object,
                                      const OrigMeshData &orig_mesh_data,
                                      StringRef name,
                                      int64_t elems_num,
                                      bke::AttrDomain domain = bke::AttrDomain::Point);
  /** #direct_corner_tris_ for the current #direct_mesh_tris_. */
  bool ensure_direct_corner_tris(const Object &object, const OrigMeshData &orig_mesh_data);
  /** Frees the direct triangle batches (not the index buffers), e.g. for a new vertex buffer. */
  void free_direct_tris_batches();
  gpu::StorageBuf *ensure_direct_face_color_tris(const Object &object,
                                                 const OrigMeshData &orig_mesh_data,
                                                 StringRef name);
  /** #direct_face_normals_ up to date and wrapped; null where the mesh isn't drawn in 2 parts. */
  gpu::VertBuf *ensure_direct_face_normal_tris(const Object &object,
                                               const OrigMeshData &orig_mesh_data);
  void free_direct_face_normals();
  bool ensure_direct_array(DirectArray &array,
                           const GPUVertFormat &format,
                           const void *data,
                           int64_t len);
  void ensure_direct_face_set_colors(const Object &object,
                                     const OrigMeshData &orig_mesh_data,
                                     int64_t verts_num);
  Span<gpu::IndexBufPtr> ensure_direct_tri_indices(const Object &object,
                                                   const OrigMeshData &orig_mesh_data,
                                                   const IndexMask &node_mask,
                                                   bool coarse);
  Span<gpu::IndexBufPtr> ensure_direct_lines_indices(const Object &object,
                                                     const OrigMeshData &orig_mesh_data,
                                                     const IndexMask &node_mask,
                                                     bool coarse);
};

void DrawCacheImpl::AttributeData::tag_dirty(const IndexMask &node_mask)
{
  this->dirty_nodes.resize(std::max(this->dirty_nodes.size(), node_mask.min_array_size()), false);
  node_mask.set_bits(this->dirty_nodes);
  /* Changed everywhere: extracted whole. */
  if (!this->moved_tiles.is_empty()) {
    node_mask.foreach_index([&](const int i) { this->moved_tiles.remove(i); });
  }
}

void DrawCacheImpl::tag_positions_changed(const IndexMask &node_mask)
{
  this->sharit_tag_positions();
  direct_packed_normals_dirty_ = true;
#ifdef WITH_APPLE_CROSSPLATFORM
  GHOST_iosLatencyStep();
#endif
  if (!grid_cones_.is_empty()) {
    grid_cones_dirty_.resize(std::max(grid_cones_dirty_.size(), node_mask.min_array_size()),
                             false);
    node_mask.set_bits(grid_cones_dirty_);
    grid_cones_last_tag_ = BLI_time_now_seconds();
  }
  if (!direct_cones_.is_empty()) {
    direct_cones_dirty_.resize(
        std::max(direct_cones_dirty_.size(), node_mask.min_array_size()), false);
    node_mask.set_bits(direct_cones_dirty_);
  }
  if (DrawCacheImpl::AttributeData *data = attribute_vbos_.lookup_ptr(CustomRequest::Position)) {
    data->tag_dirty(node_mask);
  }
  if (DrawCacheImpl::AttributeData *data = attribute_vbos_.lookup_ptr(CustomRequest::Normal)) {
    data->tag_dirty(node_mask);
  }
  if (direct_face_normals_.data) {
    BitVector<> &dirty = direct_face_normals_.dirty_nodes;
    dirty.resize(std::max(dirty.size(), node_mask.min_array_size()), false);
    node_mask.set_bits(dirty);
  }
}

void DrawCacheImpl::tag_positions_changed_in_tiles(const IndexMask &node_mask,
                                                   const Map<int, BitVector<>> &node_tiles)
{
  this->sharit_tag_positions();
#ifdef WITH_APPLE_CROSSPLATFORM
  GHOST_iosLatencyStep();
#endif
  if (!grid_cones_.is_empty()) {
    grid_cones_dirty_.resize(std::max(grid_cones_dirty_.size(), node_mask.min_array_size()),
                             false);
    node_mask.set_bits(grid_cones_dirty_);
    grid_cones_last_tag_ = BLI_time_now_seconds();
  }
  for (const CustomRequest request : {CustomRequest::Position, CustomRequest::Normal}) {
    AttributeData *data = attribute_vbos_.lookup_ptr(request);
    if (data == nullptr) {
      continue;
    }
    data->dirty_nodes.resize(std::max(data->dirty_nodes.size(), node_mask.min_array_size()),
                             false);
    node_mask.foreach_index([&](const int i) {
      const BitVector<> *tiles = node_tiles.lookup_ptr(i);
      const bool dirty = data->dirty_nodes[i];
      /* Tiles add to the ones already waiting; a node already waiting to be extracted whole
       * (or without tiles now) is extracted whole. */
      BitVector<> *entry = data->moved_tiles.lookup_ptr(i);
      if (tiles && !dirty) {
        data->moved_tiles.add_overwrite(i, *tiles);
      }
      else if (tiles && entry && entry->size() == tiles->size()) {
        for (const int64_t t : tiles->index_range()) {
          if ((*tiles)[t]) {
            (*entry)[t].set();
          }
        }
      }
      else {
        data->moved_tiles.remove(i);
      }
      data->dirty_nodes[i].set();
    });
  }
}

void DrawCacheImpl::sharit_tag(const IndexMask &node_mask, const bool all)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  /* The SHARiT style and Touch: SHARiT's frame reads them (its partial frames). */
  if (!ELEM(U.interface_style.style, USER_INTERFACE_STYLE_NATIVE_IOS, USER_INTERFACE_STYLE_TOUCH))
  {
    return;
  }
  if (all) {
    sharit_tagged_all_ = true;
    return;
  }
  sharit_tagged_.resize(std::max(sharit_tagged_.size(), node_mask.min_array_size()), false);
  node_mask.set_bits(sharit_tagged_);
#else
  UNUSED_VARS(node_mask, all);
#endif
}

void DrawCacheImpl::sharit_tag_positions()
{
#ifdef WITH_APPLE_CROSSPLATFORM
  if (ELEM(U.interface_style.style, USER_INTERFACE_STYLE_NATIVE_IOS, USER_INTERFACE_STYLE_TOUCH))
  {
    sharit_tagged_positions_ = true;
  }
#endif
}

SharitChanges DrawCacheImpl::sharit_changes_take(const bke::pbvh::Tree &pbvh)
{
  /* An identity of its own for each cache (a new cache can come at an old one's address). */
  static uint64_t next_id = 0;
  if (sharit_id_ == 0) {
    sharit_id_ = ++next_id;
  }
  SharitChanges result;
  result.cache_id = sharit_id_;
  result.all = sharit_tagged_all_;
  result.positions = sharit_tagged_positions_;
  const auto add_nodes = [&](const auto nodes) {
    const int64_t num = std::min<int64_t>(nodes.size(), sharit_tagged_.size());
    for (int64_t i = 0; i < num; i++) {
      if (!sharit_tagged_[i]) {
        continue;
      }
      const Bounds<float3> &b = nodes[i].bounds();
      if (b.min.x > b.max.x || b.min.y > b.max.y || b.min.z > b.max.z) {
        continue;
      }
      result.bounds = result.bounds ? Bounds<float3>{math::min(result.bounds->min, b.min),
                                                     math::max(result.bounds->max, b.max)} :
                                      b;
    }
  };
  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh:
      add_nodes(pbvh.nodes<bke::pbvh::MeshNode>());
      break;
    case bke::pbvh::Type::Grids:
      add_nodes(pbvh.nodes<bke::pbvh::GridsNode>());
      break;
    case bke::pbvh::Type::BMesh:
      add_nodes(pbvh.nodes<bke::pbvh::BMeshNode>());
      break;
  }
  sharit_tagged_.clear();
  sharit_tagged_all_ = false;
  sharit_tagged_positions_ = false;
  return result;
}

void DrawCacheImpl::tag_visibility_changed(const IndexMask &node_mask)
{
  this->sharit_tag(node_mask, true);
  /* SHARiT (F6): hidden faces leave the index buffers, so the wire edge bits are redone too. */
  direct_wire_tris_dirty_ = true;
  dirty_topology_.resize(std::max(dirty_topology_.size(), node_mask.min_array_size()), false);
  node_mask.set_bits(dirty_topology_);
}

void DrawCacheImpl::tag_topology_changed(const IndexMask &node_mask)
{
  /* Currently the only times where topology changes are for BMesh dynamic topology, where tagging
   * a visibility update deletes all the GPU data anyway. */
  this->tag_visibility_changed(node_mask);
}

void DrawCacheImpl::tag_face_sets_changed(const IndexMask &node_mask)
{
  this->sharit_tag(node_mask, false);
  direct_fset_tris_dirty_ = true;
  direct_face_sets_dirty_.resize(
      std::max(direct_face_sets_dirty_.size(), node_mask.min_array_size()), false);
  node_mask.set_bits(direct_face_sets_dirty_);
  if (DrawCacheImpl::AttributeData *data = attribute_vbos_.lookup_ptr(CustomRequest::FaceSet)) {
    data->tag_dirty(node_mask);
  }
}

void DrawCacheImpl::tag_masks_changed(const IndexMask &node_mask)
{
  this->sharit_tag(node_mask, false);
  if (DrawCacheImpl::AttributeData *data = attribute_vbos_.lookup_ptr(CustomRequest::Mask)) {
    data->tag_dirty(node_mask);
  }
}

void DrawCacheImpl::tag_attribute_changed(const IndexMask &node_mask, StringRef attribute_name)
{
  this->sharit_tag(node_mask, false);
  if (direct_face_colors_.name == attribute_name) {
    direct_face_colors_.dirty = true;
  }
  if (std::unique_ptr<DirectGeneric> *generic = direct_generic_.lookup_ptr_as(attribute_name)) {
    BitVector<> &dirty = (*generic)->dirty;
    dirty.resize(std::max(dirty.size(), node_mask.min_array_size()), false);
    node_mask.set_bits(dirty);
  }
  for (const auto &[data_request, data] : attribute_vbos_.items()) {
    if (const GenericRequest *request = std::get_if<GenericRequest>(&data_request)) {
      if (*request == attribute_name) {
        data.tag_dirty(node_mask);
      }
    }
  }
}

DrawCache &ensure_draw_data(std::unique_ptr<bke::pbvh::DrawCache> &ptr)
{
  if (!ptr) {
    ptr = std::make_unique<DrawCacheImpl>();
  }
  return dynamic_cast<DrawCache &>(*ptr);
}

BLI_NOINLINE static void free_ibos(const MutableSpan<gpu::IndexBufPtr> ibos,
                                   const IndexMask &node_mask)
{
  IndexMaskMemory memory;
  const IndexMask mask = IndexMask::from_intersection(node_mask, ibos.index_range(), memory);
  mask.foreach_index([&](const int i) { ibos[i].reset(); });
}

BLI_NOINLINE static void free_vbos(const MutableSpan<gpu::VertBufPtr> vbos,
                                   const IndexMask &node_mask)
{
  IndexMaskMemory memory;
  const IndexMask mask = IndexMask::from_intersection(node_mask, vbos.index_range(), memory);
  mask.foreach_index([&](const int i) { vbos[i].reset(); });
}

BLI_NOINLINE static void free_batches(const MutableSpan<gpu::Batch *> batches,
                                      const IndexMask &node_mask)
{
  IndexMaskMemory memory;
  const IndexMask mask = IndexMask::from_intersection(node_mask, batches.index_range(), memory);
  mask.foreach_index([&](const int i) { GPU_BATCH_DISCARD_SAFE(batches[i]); });
}

static const GPUVertFormat &position_format()
{
  static const GPUVertFormat format = GPU_vertformat_from_attribute(
      "pos", gpu::VertAttrType::SFLOAT_32_32_32);
  return format;
}

static const GPUVertFormat &normal_format()
{
  static const GPUVertFormat format = GPU_vertformat_from_attribute(
      "nor", gpu::VertAttrType::SNORM_16_16_16_16);
  return format;
}

/** Direct drawing: the normals as they are in the arrays (see #DrawCacheImpl::DirectArray). */
static const GPUVertFormat &direct_normal_format()
{
  static const GPUVertFormat format = GPU_vertformat_from_attribute(
      "nor", gpu::VertAttrType::SFLOAT_32_32_32);
  return format;
}

static const GPUVertFormat &mask_format()
{
  static const GPUVertFormat format = GPU_vertformat_from_attribute("msk",
                                                                    gpu::VertAttrType::SFLOAT_32);
  return format;
}

static const GPUVertFormat &face_set_format()
{
  static const GPUVertFormat format = GPU_vertformat_from_attribute(
      "fset", gpu::VertAttrType::UNORM_8_8_8_8);
  return format;
}

static GPUVertFormat attribute_format(const OrigMeshData &orig_mesh_data,
                                      const StringRef name,
                                      const bke::AttrType data_type)
{
  GPUVertFormat format = init_format_for_attribute(data_type, "data");

  bool is_render, is_active;
  const char *prefix = "a";

  if (CD_TYPE_AS_MASK(*bke::attr_type_to_custom_data_type(data_type))) {
    prefix = "c";
    is_active = orig_mesh_data.active_color == name;
    is_render = orig_mesh_data.default_color == name;
  }
  if (data_type == bke::AttrType::Float2) {
    prefix = "u";
    is_active = orig_mesh_data.active_uv_map == name;
    is_render = orig_mesh_data.default_uv_map == name;
  }

  DRW_cdlayer_attr_aliases_add(&format, prefix, data_type, name, is_render, is_active);
  return format;
}

inline short4 normal_float_to_short(const float3 &value)
{
  short3 result;
  normal_float_to_short_v3(result, value);
  return short4(result.x, result.y, result.z, 0);
}

template<typename T>
void extract_data_vert_mesh(const OffsetIndices<int> faces,
                            const Span<int> corner_verts,
                            const Span<T> attribute,
                            const Span<int> face_indices,
                            gpu::VertBuf &vbo)
{
  PRF_scope(ProfileCategory::Draw);
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;
  VBOType *data = vbo.data<VBOType>().data();
  for (const int face : face_indices) {
    for (const int vert : corner_verts.slice(faces[face])) {
      *data = Converter::convert(attribute[vert]);
      data++;
    }
  }
}

template<typename T>
void extract_data_face_mesh(const OffsetIndices<int> faces,
                            const Span<T> attribute,
                            const Span<int> face_indices,
                            gpu::VertBuf &vbo)
{
  PRF_scope(ProfileCategory::Draw);
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;

  VBOType *data = vbo.data<VBOType>().data();
  for (const int face : face_indices) {
    const int face_size = faces[face].size();
    std::fill_n(data, face_size, Converter::convert(attribute[face]));
    data += face_size;
  }
}

template<typename T>
void extract_data_corner_mesh(const OffsetIndices<int> faces,
                              const Span<T> attribute,
                              const Span<int> face_indices,
                              gpu::VertBuf &vbo)
{
  PRF_scope(ProfileCategory::Draw);
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;

  VBOType *data = vbo.data<VBOType>().data();
  for (const int face : face_indices) {
    for (const int corner : faces[face]) {
      *data = Converter::convert(attribute[corner]);
      data++;
    }
  }
}

template<typename T> const T &bmesh_cd_vert_get(const BMVert &vert, const int offset)
{
  return *static_cast<const T *>(POINTER_OFFSET(vert.head.data, offset));
}

template<typename T> const T &bmesh_cd_loop_get(const BMLoop &loop, const int offset)
{
  return *static_cast<const T *>(POINTER_OFFSET(loop.head.data, offset));
}

template<typename T> const T &bmesh_cd_face_get(const BMFace &face, const int offset)
{
  return *static_cast<const T *>(POINTER_OFFSET(face.head.data, offset));
}

template<typename T>
void extract_data_vert_bmesh(const Set<BMFace *, 0> &faces, const int cd_offset, gpu::VertBuf &vbo)
{
  PRF_scope(ProfileCategory::Draw);
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;
  VBOType *data = vbo.data<VBOType>().data();

  for (const BMFace *face : faces) {
    if (BM_elem_flag_test(face, BM_ELEM_HIDDEN)) {
      continue;
    }
    const BMLoop *l = face->l_first;
    *data = Converter::convert(bmesh_cd_vert_get<T>(*l->prev->v, cd_offset));
    data++;
    *data = Converter::convert(bmesh_cd_vert_get<T>(*l->v, cd_offset));
    data++;
    *data = Converter::convert(bmesh_cd_vert_get<T>(*l->next->v, cd_offset));
    data++;
  }
}

template<typename T>
void extract_data_face_bmesh(const Set<BMFace *, 0> &faces, const int cd_offset, gpu::VertBuf &vbo)
{
  PRF_scope(ProfileCategory::Draw);
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;
  VBOType *data = vbo.data<VBOType>().data();

  for (const BMFace *face : faces) {
    if (BM_elem_flag_test(face, BM_ELEM_HIDDEN)) {
      continue;
    }
    std::fill_n(data, 3, Converter::convert(bmesh_cd_face_get<T>(*face, cd_offset)));
    data += 3;
  }
}

template<typename T>
void extract_data_corner_bmesh(const Set<BMFace *, 0> &faces,
                               const int cd_offset,
                               gpu::VertBuf &vbo)
{
  PRF_scope(ProfileCategory::Draw);
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;
  VBOType *data = vbo.data<VBOType>().data();

  for (const BMFace *face : faces) {
    if (BM_elem_flag_test(face, BM_ELEM_HIDDEN)) {
      continue;
    }
    const BMLoop *l = face->l_first;
    *data = Converter::convert(bmesh_cd_loop_get<T>(*l->prev, cd_offset));
    data++;
    *data = Converter::convert(bmesh_cd_loop_get<T>(*l, cd_offset));
    data++;
    *data = Converter::convert(bmesh_cd_loop_get<T>(*l->next, cd_offset));
    data++;
  }
}

static int count_visible_tris_bmesh(const Set<BMFace *, 0> &faces)
{
  return std::count_if(faces.begin(), faces.end(), [&](const BMFace *face) {
    return !BM_elem_flag_test_bool(face, BM_ELEM_HIDDEN);
  });
}

DrawCacheImpl::~DrawCacheImpl()
{
  free_batches(lines_batches_, lines_batches_.index_range());
  free_batches(lines_batches_coarse_, lines_batches_coarse_.index_range());
  for (MutableSpan<gpu::Batch *> batches : tris_batches_.values()) {
    free_batches(batches, batches.index_range());
  }
  free_batches(direct_lines_batches_, direct_lines_batches_.index_range());
  free_batches(direct_lines_batches_coarse_, direct_lines_batches_coarse_.index_range());
  for (MutableSpan<gpu::Batch *> batches : direct_tris_batches_.values()) {
    free_batches(batches, batches.index_range());
  }
  this->free_direct_mesh_tris();
  if (direct_face_colors_.buf) {
    GPU_storagebuf_free(direct_face_colors_.buf);
    direct_face_colors_.buf = nullptr;
  }
  this->free_direct_face_normals();
}

void DrawCacheImpl::free_direct_face_normals()
{
  DirectFaceNormals &fn = direct_face_normals_;
  /* The memory first, while still wrapped: freeing it waits for GPU work still reading it (the
   * allocator hook, #MTLVertBuf::wrap_host_memory); then the buffer. */
  if (fn.data) {
    MEM_delete_void(static_cast<void *>(fn.data));
  }
  fn = {};
}

void DrawCacheImpl::free_grid_range_batches()
{
  for (GridRangeBatch &entry : grid_range_batches_.values()) {
    GPU_BATCH_DISCARD_SAFE(entry.batch);
  }
  grid_range_batches_.clear();
}

void DrawCacheImpl::free_direct_mesh_tris()
{
  /* Grid ranges point into the nodes' index buffers, which may go too; and a topology change
   * (hiding) changes whether the grids are closed. */
  this->free_grid_range_batches();
  grids_closed_ = -1;
  grid_cones_ = {};
  grid_cones_dirty_.clear_and_shrink();
  grid_cones_dirty_grids_.clear_and_shrink();

  for (Map<uint64_t, MergedEntry> &entries : direct_merged_.values()) {
    for (MergedEntry &entry : entries.values()) {
      GPU_BATCH_DISCARD_SAFE(entry.batch);
    }
  }
  direct_merged_.clear();
  direct_mesh_tris_lod_.reset();
  direct_mesh_tri_offsets_lod_ = {};
  direct_node_mean_edge_ = {};
  dense_lod_level_ = {};
  if (!direct_mesh_tris_) {
    return;
  }
  /* The nodes' batches and index buffers are ranges of the shared buffer: all go. */
  for (MutableSpan<gpu::Batch *> batches : direct_tris_batches_.values()) {
    free_batches(batches, batches.index_range());
  }
  direct_tris_ibos_.clear();
  direct_mesh_tris_.reset();
  direct_corner_tris_.reset();
  direct_mesh_tri_offsets_ = {};
  direct_mesh_parts_ = 1;
  direct_mesh_sharp_key_ = nullptr;
  direct_face_colors_.dirty = true;
  direct_face_normals_.all_dirty = true;
  direct_mesh_closed_ = false;
  direct_cones_ = {};
  direct_cones_dirty_.clear_and_shrink();
  direct_fset_tri_colors_ = {};
  if (direct_fset_tri_buf_) {
    GPU_storagebuf_free(direct_fset_tri_buf_);
    direct_fset_tri_buf_ = nullptr;
  }
  direct_fset_tris_dirty_ = true;
  direct_wire_tri_words_ = 0;
  if (direct_wire_tri_buf_) {
    GPU_storagebuf_free(direct_wire_tri_buf_);
    direct_wire_tri_buf_ = nullptr;
  }
  direct_wire_tris_dirty_ = true;
}

gpu::StorageBuf *DrawCacheImpl::ensure_direct_wire_edge_tris(const Object &object,
                                                             const OrigMeshData &orig_mesh_data)
{
  PRF_scope(ProfileCategory::Draw);
  if (!direct_mesh_tris_) {
    return nullptr;
  }
  const int64_t tris_num = direct_mesh_tri_offsets_.last() / 3;
  const int64_t words = (tris_num + 9) / 10;
  if (!direct_wire_tris_dirty_ && direct_wire_tri_buf_ &&
      direct_wire_tri_words_ == std::max<int64_t>(words, 1))
  {
    return direct_wire_tri_buf_;
  }
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int3> corner_tris = mesh.corner_tris();
  const VArraySpan hide_poly = *orig_mesh_data.attributes.lookup<bool>(".hide_poly",
                                                                       bke::AttrDomain::Face);
  const int parts = direct_mesh_parts_;
  Span<bool> sharp_faces;
  if (parts == 2 && (mesh_shading(orig_mesh_data.attributes, &sharp_faces) != MeshShading::Mixed ||
                     sharp_faces.size() != faces.size()))
  {
    return nullptr;
  }
  /* Each triangle's 3 bits first (a byte each), packed after: nodes write their own ranges. */
  Array<uint8_t> bits(tris_num, 0);
  const Span<int64_t> offsets = direct_mesh_tri_offsets_;
  const int64_t nodes_num = nodes.size();
  threading::parallel_for(IndexRange(parts * nodes_num), 16, [&](const IndexRange range) {
    for (const int64_t node_part : range) {
      const int i = int(node_part % nodes_num);
      const bool flat_part = node_part >= nodes_num;
      int64_t tri = offsets[node_part] / 3;
      for (const int face : nodes[i].faces()) {
        if (!hide_poly.is_empty() && hide_poly[face]) {
          continue;
        }
        if (parts == 2 && sharp_faces[face] != flat_part) {
          continue;
        }
        const IndexRange face_corners = faces[face];
        const int size = int(face_corners.size());
        /* An edge between corners a and b is a face's edge when they are neighbors in its loop. */
        const auto face_edge = [&](const int a, const int b) {
          const int d = std::abs(a - b);
          return d == 1 || d == size - 1;
        };
        for (const int3 &ct : corner_tris.slice(bke::mesh::face_triangles_range(faces, face))) {
          const int c0 = ct[0] - int(face_corners.start());
          const int c1 = ct[1] - int(face_corners.start());
          const int c2 = ct[2] - int(face_corners.start());
          bits[tri] = uint8_t((face_edge(c1, c2) ? 1 : 0) | (face_edge(c2, c0) ? 2 : 0) |
                              (face_edge(c0, c1) ? 4 : 0));
          tri++;
        }
      }
      /* Triangle k of the mask is triangle k of the index buffer (dense's review). */
      BLI_assert(tri == offsets[node_part + 1] / 3);
    }
  });
  /* Kept on the GPU only (dense's review): the CPU copy goes after the upload. */
  Array<uint32_t> packed_words(std::max<int64_t>(words, 1));
  MutableSpan<uint32_t> packed = packed_words;
  threading::parallel_for(packed.index_range(), 4096, [&](const IndexRange range) {
    for (const int64_t w : range) {
      uint32_t v = 0;
      for (int k = 0; k < 10; k++) {
        const int64_t t = w * 10 + k;
        if (t < tris_num) {
          v |= uint32_t(bits[t]) << (3 * k);
        }
      }
      packed[w] = v;
    }
  });
  const size_t size = size_t(packed.size()) * sizeof(uint32_t);
  if (direct_wire_tri_buf_ && GPU_storagebuf_usage_size_get(direct_wire_tri_buf_) != size) {
    GPU_storagebuf_free(direct_wire_tri_buf_);
    direct_wire_tri_buf_ = nullptr;
  }
  if (!direct_wire_tri_buf_) {
    direct_wire_tri_buf_ = GPU_storagebuf_create_ex(
        size, packed.data(), GPU_USAGE_DYNAMIC, "sculpt wire edge triangles");
  }
  else {
    GPU_storagebuf_update(direct_wire_tri_buf_, packed.data());
  }
  direct_wire_tri_words_ = packed.size();
  direct_wire_tris_dirty_ = false;
  return direct_wire_tri_buf_;
}

gpu::StorageBuf *DrawCacheImpl::ensure_direct_face_set_tris(const Object &object,
                                                           const OrigMeshData &orig_mesh_data)
{
  PRF_scope(ProfileCategory::Draw);
  const VArray<int> face_sets = *orig_mesh_data.attributes.lookup<int>(".sculpt_face_set",
                                                                       bke::AttrDomain::Face);
  if (!face_sets || !direct_mesh_tris_) {
    return nullptr;
  }
  const int2 seed_default(orig_mesh_data.face_set_seed, orig_mesh_data.face_set_default);
  const int64_t tris_num = direct_mesh_tri_offsets_.last() / 3;
  if (!direct_fset_tris_dirty_ && direct_fset_tri_buf_ &&
      direct_fset_tri_colors_.size() == tris_num && seed_default == direct_fset_tris_seed_default_)
  {
    return direct_fset_tri_buf_;
  }
  /* As the per-node buffers (#update_face_sets_mesh): white for the default face set. */
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  const VArraySpan<int> face_sets_span(face_sets);
  const VArraySpan hide_poly = *orig_mesh_data.attributes.lookup<bool>(".hide_poly",
                                                                       bke::AttrDomain::Face);
  direct_fset_tri_colors_.reinitialize(tris_num);
  MutableSpan<uint32_t> colors = direct_fset_tri_colors_;
  const Span<int64_t> offsets = direct_mesh_tri_offsets_;
  /* In the index buffer's order: each part's faces (#direct_mesh_parts_). */
  const int parts = direct_mesh_parts_;
  Span<bool> sharp_faces;
  if (parts == 2 && (mesh_shading(orig_mesh_data.attributes, &sharp_faces) != MeshShading::Mixed ||
                     sharp_faces.size() != faces.size()))
  {
    return nullptr;
  }
  const int64_t nodes_num = nodes.size();
  threading::parallel_for(IndexRange(parts * nodes_num), 16, [&](const IndexRange range) {
    for (const int64_t node_part : range) {
      const int i = int(node_part % nodes_num);
      const bool flat_part = node_part >= nodes_num;
      int64_t tri = offsets[node_part] / 3;
      for (const int face : nodes[i].faces()) {
        if (!hide_poly.is_empty() && hide_poly[face]) {
          continue;
        }
        if (parts == 2 && sharp_faces[face] != flat_part) {
          continue;
        }
        uchar4 color{UCHAR_MAX};
        const int fset = face_sets_span[face];
        if (fset != seed_default.y) {
          BKE_paint_face_set_overlay_color_get(fset, seed_default.x, color);
        }
        uint32_t packed;
        memcpy(&packed, &color, sizeof(packed));
        const int tris = bke::mesh::face_triangles_num(faces[face].size());
        colors.slice(tri, tris).fill(packed);
        tri += tris;
      }
    }
  });
  if (direct_fset_tri_buf_ && GPU_storagebuf_usage_size_get(direct_fset_tri_buf_) !=
                                  size_t(tris_num) * sizeof(uint32_t))
  {
    GPU_storagebuf_free(direct_fset_tri_buf_);
    direct_fset_tri_buf_ = nullptr;
  }
  if (!direct_fset_tri_buf_) {
    direct_fset_tri_buf_ = GPU_storagebuf_create_ex(size_t(tris_num) * sizeof(uint32_t),
                                                    colors.data(),
                                                    GPU_USAGE_DYNAMIC,
                                                    "sculpt face set triangles");
  }
  else {
    GPU_storagebuf_update(direct_fset_tri_buf_, colors.data());
  }
  direct_fset_tris_dirty_ = false;
  direct_fset_tris_seed_default_ = seed_default;
  return direct_fset_tri_buf_;
}

void DrawCacheImpl::calc_direct_cones(const Object &object, const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int3> corner_tris = mesh.corner_tris();
  const Span<int> corner_verts = mesh.corner_verts();
  const Span<float3> positions = bke::pbvh::vert_positions_eval_from_eval(object);
  const auto foreach_tri = [&](const int node, const auto &fn) {
    for (const int face : nodes[node].faces()) {
      for (const int3 &tri : corner_tris.slice(bke::mesh::face_triangles_range(faces, face))) {
        fn(positions[corner_verts[tri[0]]], positions[corner_verts[tri[1]]],
           positions[corner_verts[tri[2]]]);
      }
    }
  };
  node_mask.foreach_index(
      [&](const int i) {
        NodeCone cone;
        float3 sum(0.0f);
        Bounds<float3> bounds(float3(FLT_MAX), float3(-FLT_MAX));
        bool any = false;
        foreach_tri(i, [&](const float3 &a, const float3 &b, const float3 &c) {
          bounds.min = math::min(math::min(bounds.min, a), math::min(b, c));
          bounds.max = math::max(math::max(bounds.max, a), math::max(b, c));
          any = true;
          const float3 n = math::cross(b - a, c - a);
          const float len = math::length(n);
          /* Degenerate triangles cover no pixels. */
          if (len > 1e-30f) {
            sum += n / len;
          }
        });
        const float sum_len = math::length(sum);
        if (any && sum_len > 1e-6f) {
          const float3 axis = sum / sum_len;
          float min_dot = 1.0f;
          float radius_sq = 0.0f;
          const float3 center = (bounds.min + bounds.max) * 0.5f;
          foreach_tri(i, [&](const float3 &a, const float3 &b, const float3 &c) {
            radius_sq = std::max({radius_sq,
                                  math::distance_squared(a, center),
                                  math::distance_squared(b, center),
                                  math::distance_squared(c, center)});
            const float3 n = math::cross(b - a, c - a);
            const float len = math::length(n);
            if (len > 1e-30f) {
              min_dot = std::min(min_dot, math::dot(n / len, axis));
            }
          });
          /* A margin for rounding: the cone a little wider, the sphere a little bigger. */
          min_dot -= 1e-4f;
          if (min_dot > 0.0f) {
            cone.axis = axis;
            cone.cos_angle = min_dot;
            cone.sin_angle = std::sqrt(std::max(0.0f, 1.0f - min_dot * min_dot));
            cone.center = center;
            cone.radius = std::sqrt(radius_sq) * 1.0001f + 1e-6f;
          }
        }
        direct_cones_[i] = cone;
      },
      exec_mode::grain_size(1));
}

void DrawCacheImpl::free_nodes_with_changed_topology(const bke::pbvh::Tree &pbvh)
{
  PRF_scope(ProfileCategory::Draw);
  /* NOTE: Theoretically we shouldn't need to free batches with a changed triangle count, but
   * currently it's the simplest way to reallocate all the GPU data while keeping everything in a
   * consistent state. */
  IndexMaskMemory memory;
  const IndexMask nodes_to_free = IndexMask::from_bits(dirty_topology_, memory);
  if (nodes_to_free.is_empty()) {
    return;
  }

  dirty_topology_.clear_and_shrink();

  free_ibos(lines_ibos_, nodes_to_free);
  free_ibos(lines_ibos_coarse_, nodes_to_free);
  free_ibos(tris_ibos_, nodes_to_free);
  free_ibos(tris_ibos_coarse_, nodes_to_free);
  if (pbvh.type() == bke::pbvh::Type::BMesh) {
    /* For BMesh, VBOs are only filled with data for visible triangles, and topology can also
     * completely change due to dynamic topology, so VBOs must be rebuilt from scratch. For other
     * types, actual topology doesn't change, and visibility changes are accounted for by the index
     * buffers. */
    for (AttributeData &data : attribute_vbos_.values()) {
      free_vbos(data.vbos, nodes_to_free);
    }
  }

  free_batches(lines_batches_, nodes_to_free);
  free_batches(lines_batches_coarse_, nodes_to_free);
  for (MutableSpan<gpu::Batch *> batches : tris_batches_.values()) {
    free_batches(batches, nodes_to_free);
  }

  /* Dense meshes: the nodes' triangles share one buffer, made again whole. */
  this->free_direct_mesh_tris();
  free_ibos(direct_tris_ibos_, nodes_to_free);
  free_ibos(direct_tris_ibos_coarse_, nodes_to_free);
  free_ibos(direct_lines_ibos_, nodes_to_free);
  free_ibos(direct_lines_ibos_coarse_, nodes_to_free);
  free_batches(direct_lines_batches_, nodes_to_free);
  free_batches(direct_lines_batches_coarse_, nodes_to_free);
  for (MutableSpan<gpu::Batch *> batches : direct_tris_batches_.values()) {
    free_batches(batches, nodes_to_free);
  }
}

BLI_NOINLINE static void ensure_vbos_allocated_mesh(const Object &object,
                                                    const GPUVertFormat &format,
                                                    const IndexMask &node_mask,
                                                    const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  node_mask.foreach_index(
      [&](const int i) {
        if (!vbos[i]) {
          vbos[i] = gpu::VertBufPtr(GPU_vertbuf_create_with_format(format));
        }
        GPU_vertbuf_data_alloc(*vbos[i], nodes[i].corners_num());
      },
      exec_mode::grain_size(64));
}

BLI_NOINLINE static void ensure_vbos_allocated_grids(const Object &object,
                                                     const GPUVertFormat &format,
                                                     const BitSpan use_flat_layout,
                                                     const IndexMask &node_mask,
                                                     const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  node_mask.foreach_index(
      [&](const int i) {
        if (!vbos[i]) {
          vbos[i] = gpu::VertBufPtr(GPU_vertbuf_create_with_format(format));
        }
        const int verts_per_grid = use_flat_layout[i] ? square_i(subdiv_ccg.grid_size - 1) * 4 :
                                                        square_i(subdiv_ccg.grid_size);
        const int verts_num = nodes[i].grids().size() * verts_per_grid;
        GPU_vertbuf_data_alloc(*vbos[i], verts_num);
      },
      exec_mode::grain_size(64));
}

BLI_NOINLINE static void ensure_vbos_allocated_bmesh(const Object &object,
                                                     const GPUVertFormat &format,
                                                     const IndexMask &node_mask,
                                                     const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
  node_mask.foreach_index(
      [&](const int i) {
        if (!vbos[i]) {
          vbos[i] = gpu::VertBufPtr(GPU_vertbuf_create_with_format(format));
        }
        const Set<BMFace *, 0> &faces = BKE_pbvh_bmesh_node_faces(
            &const_cast<bke::pbvh::BMeshNode &>(nodes[i]));
        const int verts_num = count_visible_tris_bmesh(faces) * 3;
        GPU_vertbuf_data_alloc(*vbos[i], verts_num);
      },
      exec_mode::grain_size(64));
}

static void update_positions_mesh(const Object &object,
                                  const IndexMask &node_mask,
                                  MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const Span<float3> vert_positions = bke::pbvh::vert_positions_eval_from_eval(object);
  ensure_vbos_allocated_mesh(object, position_format(), node_mask, vbos);
  node_mask.foreach_index(
      [&](const int i) {
        extract_data_vert_mesh<float3>(
            faces, corner_verts, vert_positions, nodes[i].faces(), *vbos[i]);
      },
      exec_mode::grain_size(1));
}

static void update_normals_mesh(const Object &object,
                                const IndexMask &node_mask,
                                MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const Span<float3> vert_normals = bke::pbvh::vert_normals_eval_from_eval(object);
  const Span<float3> face_normals = bke::pbvh::face_normals_eval_from_eval(object);
  const bke::AttributeAccessor attributes = mesh.attributes();
  const VArraySpan sharp_faces = *attributes.lookup<bool>("sharp_face", bke::AttrDomain::Face);
  ensure_vbos_allocated_mesh(object, normal_format(), node_mask, vbos);
  node_mask.foreach_index(
      [&](const int i) {
        short4 *data = vbos[i]->data<short4>().data();

        for (const int face : nodes[i].faces()) {
          if (!sharp_faces.is_empty() && sharp_faces[face]) {
            const int face_size = faces[face].size();
            std::fill_n(data, face_size, normal_float_to_short(face_normals[face]));
            data += face_size;
          }
          else {
            for (const int vert : corner_verts.slice(faces[face])) {
              *data = normal_float_to_short(vert_normals[vert]);
              data++;
            }
          }
        }
      },
      exec_mode::grain_size(1));
}

BLI_NOINLINE static void update_masks_mesh(const Object &object,
                                           const OrigMeshData &orig_mesh_data,
                                           const IndexMask &node_mask,
                                           MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const VArraySpan mask = *orig_mesh_data.attributes.lookup<float>(".sculpt_mask",
                                                                   bke::AttrDomain::Point);
  ensure_vbos_allocated_mesh(object, mask_format(), node_mask, vbos);
  if (!mask.is_empty()) {
    node_mask.foreach_index(
        [&](const int i) {
          float *data = vbos[i]->data<float>().data();
          for (const int face : nodes[i].faces()) {
            for (const int vert : corner_verts.slice(faces[face])) {
              *data = mask[vert];
              data++;
            }
          }
        },
        exec_mode::grain_size(1));
  }
  else {
    node_mask.foreach_index([&](const int i) { vbos[i]->data<float>().fill(0.0f); },
                            exec_mode::grain_size(64));
  }
}

BLI_NOINLINE static void update_face_sets_mesh(const Object &object,
                                               const OrigMeshData &orig_mesh_data,
                                               const IndexMask &node_mask,
                                               MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  const int color_default = orig_mesh_data.face_set_default;
  const int color_seed = orig_mesh_data.face_set_seed;
  const VArraySpan face_sets = *orig_mesh_data.attributes.lookup<int>(".sculpt_face_set",
                                                                      bke::AttrDomain::Face);
  ensure_vbos_allocated_mesh(object, face_set_format(), node_mask, vbos);
  if (!face_sets.is_empty()) {
    node_mask.foreach_index(
        [&](const int i) {
          uchar4 *data = vbos[i]->data<uchar4>().data();
          for (const int face : nodes[i].faces()) {
            const int id = face_sets[face];

            uchar4 fset_color(UCHAR_MAX);
            if (id != color_default) {
              BKE_paint_face_set_overlay_color_get(id, color_seed, fset_color);
            }
            else {
              /* Skip for the default color face set to render it white. */
              fset_color[0] = fset_color[1] = fset_color[2] = UCHAR_MAX;
            }

            const int face_size = faces[face].size();
            std::fill_n(data, face_size, fset_color);
            data += face_size;
          }
        },
        exec_mode::grain_size(1));
  }
  else {
    node_mask.foreach_index([&](const int i) { vbos[i]->data<uchar4>().fill(uchar4(255)); },
                            exec_mode::grain_size(64));
  }
}

BLI_NOINLINE static void update_generic_attribute_mesh(const Object &object,
                                                       const OrigMeshData &orig_mesh_data,
                                                       const IndexMask &node_mask,
                                                       const StringRef name,
                                                       MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
  const bke::GAttributeReader attr = attributes.lookup(name);
  if (!attr || attr.domain == bke::AttrDomain::Edge) {
    return;
  }
  const bke::AttrType data_type = bke::cpp_type_to_attribute_type(attr.varray.type());
  ensure_vbos_allocated_mesh(
      object, attribute_format(orig_mesh_data, name, data_type), node_mask, vbos);
  node_mask.foreach_index(
      [&](const int i) {
        bke::attribute_math::to_static_type(attr.varray.type(), [&]<typename T>() {
          if constexpr (!std::is_void_v<typename AttributeConverter<T>::VBOType>) {
            const VArraySpan<T> src = attr.varray.typed<T>();
            switch (attr.domain) {
              case bke::AttrDomain::Point:
                extract_data_vert_mesh<T>(faces, corner_verts, src, nodes[i].faces(), *vbos[i]);
                break;
              case bke::AttrDomain::Face:
                extract_data_face_mesh<T>(faces, src, nodes[i].faces(), *vbos[i]);
                break;
              case bke::AttrDomain::Corner:
                extract_data_corner_mesh<T>(faces, src, nodes[i].faces(), *vbos[i]);
                break;
              default:
                BLI_assert_unreachable();
            }
          }
        });
      },
      exec_mode::grain_size(1));
}

BLI_NOINLINE static void fill_positions_grids(const Object &object,
                                              const BitSpan use_flat_layout,
                                              const IndexMask &node_mask,
                                              const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const Span<float3> positions = subdiv_ccg.positions;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  ensure_vbos_allocated_grids(object, position_format(), use_flat_layout, node_mask, vbos);
  node_mask.foreach_index(
      [&](const int i) {
        float3 *data = vbos[i]->data<float3>().data();
        if (use_flat_layout[i]) {
          const int grid_size_1 = key.grid_size - 1;
          for (const int grid : nodes[i].grids()) {
            const Span<float3> grid_positions = positions.slice(bke::ccg::grid_range(key, grid));
            for (int y = 0; y < grid_size_1; y++) {
              for (int x = 0; x < grid_size_1; x++) {
                *data = grid_positions[CCG_grid_xy_to_index(key.grid_size, x, y)];
                data++;
                *data = grid_positions[CCG_grid_xy_to_index(key.grid_size, x + 1, y)];
                data++;
                *data = grid_positions[CCG_grid_xy_to_index(key.grid_size, x + 1, y + 1)];
                data++;
                *data = grid_positions[CCG_grid_xy_to_index(key.grid_size, x, y + 1)];
                data++;
              }
            }
          }
        }
        else {
          for (const int grid : nodes[i].grids()) {
            const Span<float3> grid_positions = positions.slice(bke::ccg::grid_range(key, grid));
            std::copy_n(grid_positions.data(), grid_positions.size(), data);
            data += grid_positions.size();
          }
        }
      },
      exec_mode::grain_size(1));
}

BLI_NOINLINE static void fill_normals_grids(const Object &object,
                                            const OrigMeshData &orig_mesh_data,
                                            const BitSpan use_flat_layout,
                                            const IndexMask &node_mask,
                                            const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const Span<float3> positions = subdiv_ccg.positions;
  const Span<float3> normals = subdiv_ccg.normals;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<int> grid_to_face_map = subdiv_ccg.grid_to_face_map;
  const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
  const VArraySpan sharp_faces = *attributes.lookup<bool>("sharp_face", bke::AttrDomain::Face);
  ensure_vbos_allocated_grids(object, normal_format(), use_flat_layout, node_mask, vbos);
  node_mask.foreach_index(
      [&](const int i) {
        short4 *data = vbos[i]->data<short4>().data();

        if (use_flat_layout[i]) {
          const int grid_size_1 = key.grid_size - 1;
          for (const int grid : nodes[i].grids()) {
            const Span<float3> grid_positions = positions.slice(bke::ccg::grid_range(key, grid));
            const Span<float3> grid_normals = normals.slice(bke::ccg::grid_range(key, grid));
            if (!sharp_faces.is_empty() && sharp_faces[grid_to_face_map[grid]]) {
              for (int y = 0; y < grid_size_1; y++) {
                for (int x = 0; x < grid_size_1; x++) {
                  float3 no;
                  normal_quad_v3(no,
                                 grid_positions[CCG_grid_xy_to_index(key.grid_size, x, y + 1)],
                                 grid_positions[CCG_grid_xy_to_index(key.grid_size, x + 1, y + 1)],
                                 grid_positions[CCG_grid_xy_to_index(key.grid_size, x + 1, y)],
                                 grid_positions[CCG_grid_xy_to_index(key.grid_size, x, y)]);
                  std::fill_n(data, 4, normal_float_to_short(no));
                  data += 4;
                }
              }
            }
            else {
              for (int y = 0; y < grid_size_1; y++) {
                for (int x = 0; x < grid_size_1; x++) {
                  std::fill_n(data,
                              4,
                              normal_float_to_short(
                                  grid_normals[CCG_grid_xy_to_index(key.grid_size, x, y)]));
                  data += 4;
                }
              }
            }
          }
        }
        else {
          /* The non-flat VBO layout does not support sharp faces. */
          for (const int grid : nodes[i].grids()) {
            for (const float3 &normal : normals.slice(bke::ccg::grid_range(key, grid))) {
              *data = normal_float_to_short(normal);
              data++;
            }
          }
        }
      },
      exec_mode::grain_size(1));
}

BLI_NOINLINE static void fill_masks_grids(const Object &object,
                                          const BitSpan use_flat_layout,
                                          const IndexMask &node_mask,
                                          const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<float> masks = subdiv_ccg.masks;
  ensure_vbos_allocated_grids(object, mask_format(), use_flat_layout, node_mask, vbos);
  if (!masks.is_empty()) {
    node_mask.foreach_index(
        [&](const int i) {
          float *data = vbos[i]->data<float>().data();
          if (use_flat_layout[i]) {
            const int grid_size_1 = key.grid_size - 1;
            for (const int grid : nodes[i].grids()) {
              const Span<float> grid_masks = masks.slice(bke::ccg::grid_range(key, grid));
              for (int y = 0; y < grid_size_1; y++) {
                for (int x = 0; x < grid_size_1; x++) {
                  *data = grid_masks[CCG_grid_xy_to_index(key.grid_size, x, y)];
                  data++;
                  *data = grid_masks[CCG_grid_xy_to_index(key.grid_size, x + 1, y)];
                  data++;
                  *data = grid_masks[CCG_grid_xy_to_index(key.grid_size, x + 1, y + 1)];
                  data++;
                  *data = grid_masks[CCG_grid_xy_to_index(key.grid_size, x, y + 1)];
                  data++;
                }
              }
            }
          }
          else {
            for (const int grid : nodes[i].grids()) {
              const Span<float> grid_masks = masks.slice(bke::ccg::grid_range(key, grid));
              std::copy_n(grid_masks.data(), grid_masks.size(), data);
              data += grid_masks.size();
            }
          }
        },
        exec_mode::grain_size(1));
  }
  else {
    node_mask.foreach_index([&](const int i) { vbos[i]->data<float>().fill(0.0f); },
                            exec_mode::grain_size(64));
  }
}

BLI_NOINLINE static void fill_face_sets_grids(const Object &object,
                                              const OrigMeshData &orig_mesh_data,
                                              const BitSpan use_flat_layout,
                                              const IndexMask &node_mask,
                                              const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int color_default = orig_mesh_data.face_set_default;
  const int color_seed = orig_mesh_data.face_set_seed;
  const Span<int> grid_to_face_map = subdiv_ccg.grid_to_face_map;
  const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
  ensure_vbos_allocated_grids(object, face_set_format(), use_flat_layout, node_mask, vbos);
  if (const VArray<int> face_sets = *attributes.lookup<int>(".sculpt_face_set",
                                                            bke::AttrDomain::Face))
  {
    const VArraySpan<int> face_sets_span(face_sets);
    node_mask.foreach_index(
        [&](const int i) {
          const Span<int> grids = nodes[i].grids();
          const int verts_per_grid = use_flat_layout[i] ? square_i(key.grid_size - 1) * 4 :
                                                          square_i(key.grid_size);
          uchar4 *data = vbos[i]->data<uchar4>().data();
          for (const int i : grids.index_range()) {
            uchar4 color{UCHAR_MAX};
            const int fset = face_sets[grid_to_face_map[grids[i]]];
            if (fset != color_default) {
              BKE_paint_face_set_overlay_color_get(fset, color_seed, color);
            }

            std::fill_n(data, verts_per_grid, color);
            data += verts_per_grid;
          }
        },
        exec_mode::grain_size(1));
  }
  else {
    node_mask.foreach_index([&](const int i) { vbos[i]->data<uchar4>().fill(uchar4{UCHAR_MAX}); },
                            exec_mode::grain_size(1));
  }
}

static void calc_quad_uv(const SubdivCCG &subdiv_ccg,
                         const int uv_map_index,
                         const float grid_size_1_inv,
                         const int ptex_face_index,
                         const int grid_start,
                         const int corner,
                         const int x,
                         const int y,
                         const int offset,
                         MutableSpan<float2> result)
{
  const float grid_u = x * grid_size_1_inv;
  const float grid_v = y * grid_size_1_inv;
  float u;
  float v;
  bke::subdiv::rotate_grid_to_quad(corner, grid_u, grid_v, &u, &v);
  bke::subdiv::eval_face_varying(
      subdiv_ccg.subdiv, uv_map_index, ptex_face_index, u, v, result[grid_start + offset]);
}

static void calc_non_quad_uv(const SubdivCCG &subdiv_ccg,
                             const int uv_map_index,
                             const float grid_size_1_inv,
                             const int ptex_face_index,
                             const int grid_start,
                             const int x,
                             const int y,
                             const int offset,
                             MutableSpan<float2> result)
{
  const float u = 1.0f - (y * grid_size_1_inv);
  const float v = 1.0f - (x * grid_size_1_inv);
  bke::subdiv::eval_face_varying(
      subdiv_ccg.subdiv, uv_map_index, ptex_face_index, u, v, result[grid_start + offset]);
}

static void calc_node_uvs_for_flat_layout(const SubdivCCG &subdiv_ccg,
                                          const int uv_map_index,
                                          Span<int> grids,
                                          MutableSpan<float2> result)
{
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size_1 = key.grid_size - 1;
  const int grid_area_1 = grid_size_1 * grid_size_1;
  const int verts_per_grid = grid_area_1 * 4;

  const Span<int> face_ptex_offset = bke::subdiv::face_ptex_offset_get(subdiv_ccg.subdiv);
  const float grid_size_1_inv = 1.0f / (key.grid_size - 1);

  threading::parallel_for(grids.index_range(), 1024, [&](const IndexRange range) {
    for (const int i : range) {
      const int grid = grids[i];
      const int face_index = subdiv_ccg.grid_to_face_map[grid];
      const IndexRange face = subdiv_ccg.faces[face_index];
      const int corner = grid - face.start();
      if (face.size() == 4) {
        const int ptex_face_index = face_ptex_offset[face_index];
        for (int y = 0; y < grid_size_1; y++) {
          for (int x = 0; x < grid_size_1; x++) {
            const int start = verts_per_grid * i + CCG_grid_xy_to_index(grid_size_1, x, y) * 4;
            calc_quad_uv(subdiv_ccg,
                         uv_map_index,
                         grid_size_1_inv,
                         ptex_face_index,
                         start,
                         corner,
                         x,
                         y,
                         0,
                         result);
            calc_quad_uv(subdiv_ccg,
                         uv_map_index,
                         grid_size_1_inv,
                         ptex_face_index,
                         start,
                         corner,
                         x + 1,
                         y,
                         1,
                         result);
            calc_quad_uv(subdiv_ccg,
                         uv_map_index,
                         grid_size_1_inv,
                         ptex_face_index,
                         start,
                         corner,
                         x + 1,
                         y + 1,
                         2,
                         result);
            calc_quad_uv(subdiv_ccg,
                         uv_map_index,
                         grid_size_1_inv,
                         ptex_face_index,
                         start,
                         corner,
                         x,
                         y + 1,
                         3,
                         result);
          }
        }
      }
      else {
        const int ptex_face_index = face_ptex_offset[face_index] + corner;
        for (int y = 0; y < grid_size_1; y++) {
          for (int x = 0; x < grid_size_1; x++) {
            const int start = verts_per_grid * i + CCG_grid_xy_to_index(grid_size_1, x, y) * 4;
            calc_non_quad_uv(subdiv_ccg,
                             uv_map_index,
                             grid_size_1_inv,
                             ptex_face_index,
                             start,
                             x,
                             y,
                             0,
                             result);
            calc_non_quad_uv(subdiv_ccg,
                             uv_map_index,
                             grid_size_1_inv,
                             ptex_face_index,
                             start,
                             x + 1,
                             y,
                             1,
                             result);
            calc_non_quad_uv(subdiv_ccg,
                             uv_map_index,
                             grid_size_1_inv,
                             ptex_face_index,
                             start,
                             x + 1,
                             y + 1,
                             2,
                             result);
            calc_non_quad_uv(subdiv_ccg,
                             uv_map_index,
                             grid_size_1_inv,
                             ptex_face_index,
                             start,
                             x,
                             y + 1,
                             3,
                             result);
          }
        }
      }
    }
  });
}

static void calc_node_uvs_for_standard_layout(const SubdivCCG &subdiv_ccg,
                                              const int uv_map_index,
                                              Span<int> grids,
                                              MutableSpan<float2> result)
{
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;

  const Span<int> face_ptex_offset = bke::subdiv::face_ptex_offset_get(subdiv_ccg.subdiv);
  const float grid_size_1_inv = 1.0f / (grid_size - 1);
  threading::parallel_for(grids.index_range(), 1024, [&](const IndexRange range) {
    for (const int i : range) {
      const int grid = grids[i];
      const int face_index = subdiv_ccg.grid_to_face_map[grid];
      const IndexRange face = subdiv_ccg.faces[face_index];
      const int corner = grid - face.start();
      if (face.size() == 4) {
        const int ptex_face_index = face_ptex_offset[face_index];
        for (int y = 0; y < grid_size; y++) {
          const float grid_v = y * grid_size_1_inv;
          for (int x = 0; x < grid_size; x++) {
            const float grid_u = x * grid_size_1_inv;
            float u;
            float v;
            bke::subdiv::rotate_grid_to_quad(corner, grid_u, grid_v, &u, &v);
            const int element = i * grid_area + CCG_grid_xy_to_index(grid_size, x, y);
            bke::subdiv::eval_face_varying(
                subdiv_ccg.subdiv, uv_map_index, ptex_face_index, u, v, result[element]);
          }
        }
      }
      else {
        const int ptex_face_index = face_ptex_offset[face_index] + corner;
        for (int y = 0; y < grid_size; y++) {
          const float u = 1.0f - (y * grid_size_1_inv);
          for (int x = 0; x < grid_size; x++) {
            const float v = 1.0f - (x * grid_size_1_inv);
            const int element = i * grid_area + CCG_grid_xy_to_index(grid_size, x, y);
            bke::subdiv::eval_face_varying(
                subdiv_ccg.subdiv, uv_map_index, ptex_face_index, u, v, result[element]);
          }
        }
      }
    }
  });
}

static void calc_node_uvs(const SubdivCCG &subdiv_ccg,
                          const int uv_map_index,
                          const bke::pbvh::GridsNode &node,
                          const bool use_flat_layout,
                          MutableSpan<float2> result)
{
  const Span<int> grids = node.grids();
  if (use_flat_layout) {
    calc_node_uvs_for_flat_layout(subdiv_ccg, uv_map_index, grids, result);
  }
  if (!use_flat_layout) {
    calc_node_uvs_for_standard_layout(subdiv_ccg, uv_map_index, grids, result);
  }
}

BLI_NOINLINE static void fill_uvs_grids(const Object &object,
                                        const OrigMeshData &orig_mesh_data,
                                        const BitSpan use_flat_layout,
                                        const IndexMask &node_mask,
                                        const StringRef name,
                                        const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  ensure_vbos_allocated_grids(object,
                              attribute_format(orig_mesh_data, name, bke::AttrType::Float2),
                              use_flat_layout,
                              node_mask,
                              vbos);
  node_mask.foreach_index(
      [&](const int i) {
        float2 *data = vbos[i]->data<float2>().data();

        const int uv_channel = orig_mesh_data.uv_map_names.index_of_try(name);
        if (uv_channel == -1) [[unlikely]] {
          BLI_assert_msg(uv_channel != -1,
                         "Unable to find appropriate FVar channel for given UV map");
          std::fill_n(data, vbos[i]->data<float2>().size(), float2(0));
        }
        else {
          calc_node_uvs(subdiv_ccg,
                        uv_channel,
                        nodes[i],
                        use_flat_layout[i],
                        {data, vbos[i]->data<float2>().size()});
        }
      },
      exec_mode::grain_size(1));
}

static float4 quad_weights_from_grid(const int corner,
                                     const int x,
                                     const int y,
                                     const float grid_size_1_inv)
{
  const float grid_u = x * grid_size_1_inv;
  const float grid_v = y * grid_size_1_inv;
  float u;
  float v;
  bke::subdiv::rotate_grid_to_quad(corner, grid_u, grid_v, &u, &v);
  return bke::subdiv::quad_weights_from_uv(u, v);
}

static float4 quad_weights_from_irregular_corner(const int x,
                                                 const int y,
                                                 const float grid_size_1_inv)
{
  const float u = 1.0f - (y * grid_size_1_inv);
  const float v = 1.0f - (x * grid_size_1_inv);

  return bke::subdiv::quad_weights_from_uv(u, v);
}

template<typename T>
static void interpolate_vert_data_for_flat_layout(const SubdivCCG &subdiv_ccg,
                                                  const Span<int> corner_verts,
                                                  const Span<int> grids,
                                                  const Span<T> src,
                                                  gpu::VertBuf &vbo)
{
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;

  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size_1 = key.grid_size - 1;
  const int grid_area_1 = grid_size_1 * grid_size_1;
  const int verts_per_grid = grid_area_1 * 4;
  const float grid_size_1_inv = 1.0f / (key.grid_size - 1);
  MutableSpan<VBOType> dst = vbo.data<VBOType>();

  threading::parallel_for(grids.index_range(), 1024, [&](const IndexRange range) {
    for (const int i : range) {
      const int grid = grids[i];
      const int face_index = subdiv_ccg.grid_to_face_map[grid];
      const IndexRange face = subdiv_ccg.faces[face_index];
      const int corner = grid - face.start();
      if (face.size() == 4) {
        Span<int> face_verts = corner_verts.slice(face);
        for (int y = 0; y < grid_size_1; y++) {
          for (int x = 0; x < grid_size_1; x++) {
            const int start = verts_per_grid * i + CCG_grid_xy_to_index(grid_size_1, x, y) * 4;
            dst[start] = Converter::convert(
                bke::attribute_math::mix4(quad_weights_from_grid(corner, x, y, grid_size_1_inv),
                                          src[face_verts[0]],
                                          src[face_verts[1]],
                                          src[face_verts[2]],
                                          src[face_verts[3]]));
            dst[start + 1] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_grid(corner, x + 1, y, grid_size_1_inv),
                src[face_verts[0]],
                src[face_verts[1]],
                src[face_verts[2]],
                src[face_verts[3]]));
            dst[start + 2] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_grid(corner, x + 1, y + 1, grid_size_1_inv),
                src[face_verts[0]],
                src[face_verts[1]],
                src[face_verts[2]],
                src[face_verts[3]]));
            dst[start + 3] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_grid(corner, x, y + 1, grid_size_1_inv),
                src[face_verts[0]],
                src[face_verts[1]],
                src[face_verts[2]],
                src[face_verts[3]]));
          }
        }
      }
      else {
        const std::array<T, 4> values =
            bke::subdiv::interpolate_vert_data_for_subdivided_irregular_face<T>(
                corner_verts, face, grid, src);
        for (int y = 0; y < grid_size_1; y++) {
          for (int x = 0; x < grid_size_1; x++) {
            const int start = verts_per_grid * i + CCG_grid_xy_to_index(grid_size_1, x, y) * 4;
            dst[start] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x, y, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
            dst[start + 1] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x + 1, y, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
            dst[start + 2] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x + 1, y + 1, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
            dst[start + 3] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x, y + 1, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
          }
        }
      }
    }
  });
}

template<typename T>
static void interpolate_vert_data_for_standard_layout(const SubdivCCG &subdiv_ccg,
                                                      const Span<int> corner_verts,
                                                      const Span<int> grids,
                                                      const Span<T> src,
                                                      gpu::VertBuf &vbo)
{
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;

  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;

  const float grid_size_1_inv = 1.0f / (grid_size - 1);
  MutableSpan<VBOType> dst = vbo.data<VBOType>();
  threading::parallel_for(grids.index_range(), 1024, [&](const IndexRange range) {
    for (const int i : range) {
      const int grid = grids[i];
      const int face_index = subdiv_ccg.grid_to_face_map[grid];
      const IndexRange face = subdiv_ccg.faces[face_index];
      const int corner = grid - face.start();
      if (face.size() == 4) {
        const Span<int> face_verts = corner_verts.slice(face);
        for (int y = 0; y < grid_size; y++) {
          for (int x = 0; x < grid_size; x++) {
            const int element = i * grid_area + CCG_grid_xy_to_index(grid_size, x, y);
            dst[element] = Converter::convert(
                bke::attribute_math::mix4(quad_weights_from_grid(corner, x, y, grid_size_1_inv),
                                          src[face_verts[0]],
                                          src[face_verts[1]],
                                          src[face_verts[2]],
                                          src[face_verts[3]]));
          }
        }
      }
      else {
        const std::array<T, 4> values =
            bke::subdiv::interpolate_vert_data_for_subdivided_irregular_face<T>(
                corner_verts, face, grid, src);
        for (int y = 0; y < grid_size; y++) {
          for (int x = 0; x < grid_size; x++) {
            const int element = i * grid_area + CCG_grid_xy_to_index(grid_size, x, y);
            dst[element] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x, y, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
          }
        }
      }
    }
  });
}

BLI_NOINLINE static void calc_generic_vert_attribute_grids(const Object &object,
                                                           const OrigMeshData &orig_mesh_data,
                                                           const BitSpan &use_flat_layout,
                                                           const IndexMask &node_mask,
                                                           const StringRef name,
                                                           const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
  const GVArraySpan attr = *attributes.lookup(name);

  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const Span<int> corner_verts = mesh.corner_verts();

  node_mask.foreach_index(
      [&](const int i) {
        bke::attribute_math::to_static_type(attr.type(), [&]<typename T>() {
          if constexpr (!std::is_void_v<typename AttributeConverter<T>::VBOType>) {
            if (use_flat_layout[i]) {
              interpolate_vert_data_for_flat_layout<T>(
                  subdiv_ccg, corner_verts, nodes[i].grids(), attr.typed<T>(), *vbos[i]);
            }
            else {
              interpolate_vert_data_for_standard_layout<T>(
                  subdiv_ccg, corner_verts, nodes[i].grids(), attr.typed<T>(), *vbos[i]);
            }
          }
        });
      },
      exec_mode::grain_size(1));
}

template<typename T>
static void interpolate_corner_data_for_flat_layout(const SubdivCCG &subdiv_ccg,
                                                    const Span<int> grids,
                                                    const Span<T> src,
                                                    gpu::VertBuf &vbo)
{
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;

  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size_1 = key.grid_size - 1;
  const int grid_area_1 = grid_size_1 * grid_size_1;
  const int verts_per_grid = grid_area_1 * 4;
  const float grid_size_1_inv = 1.0f / (key.grid_size - 1);
  MutableSpan<VBOType> dst = vbo.data<VBOType>();

  threading::parallel_for(grids.index_range(), 1024, [&](const IndexRange range) {
    for (const int i : range) {
      const int grid = grids[i];
      const int face_index = subdiv_ccg.grid_to_face_map[grid];
      const IndexRange face = subdiv_ccg.faces[face_index];
      const int corner = grid - face.start();
      if (face.size() == 4) {
        for (int y = 0; y < grid_size_1; y++) {
          for (int x = 0; x < grid_size_1; x++) {
            const int start = verts_per_grid * i + CCG_grid_xy_to_index(grid_size_1, x, y) * 4;
            dst[start] = Converter::convert(
                bke::attribute_math::mix4(quad_weights_from_grid(corner, x, y, grid_size_1_inv),
                                          src[face[0]],
                                          src[face[1]],
                                          src[face[2]],
                                          src[face[3]]));
            dst[start + 1] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_grid(corner, x + 1, y, grid_size_1_inv),
                src[face[0]],
                src[face[1]],
                src[face[2]],
                src[face[3]]));
            dst[start + 2] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_grid(corner, x + 1, y + 1, grid_size_1_inv),
                src[face[0]],
                src[face[1]],
                src[face[2]],
                src[face[3]]));
            dst[start + 3] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_grid(corner, x, y + 1, grid_size_1_inv),
                src[face[0]],
                src[face[1]],
                src[face[2]],
                src[face[3]]));
          }
        }
      }
      else {
        const std::array<T, 4> values =
            bke::subdiv::interpolate_corner_data_for_subdivided_irregular_face<T>(face, grid, src);
        for (int y = 0; y < grid_size_1; y++) {
          for (int x = 0; x < grid_size_1; x++) {
            const int start = verts_per_grid * i + CCG_grid_xy_to_index(grid_size_1, x, y) * 4;
            dst[start] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x, y, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
            dst[start + 1] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x + 1, y, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
            dst[start + 2] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x + 1, y + 1, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
            dst[start + 3] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x, y + 1, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
          }
        }
      }
    }
  });
}

template<typename T>
static void interpolate_corner_data_for_standard_layout(const SubdivCCG &subdiv_ccg,
                                                        const Span<int> grids,
                                                        const Span<T> src,
                                                        gpu::VertBuf &vbo)
{
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;

  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size = key.grid_size;
  const int grid_area = key.grid_area;

  const float grid_size_1_inv = 1.0f / (grid_size - 1);
  MutableSpan<VBOType> dst = vbo.data<VBOType>();
  threading::parallel_for(grids.index_range(), 1024, [&](const IndexRange range) {
    for (const int i : range) {
      const int grid = grids[i];
      const int face_index = subdiv_ccg.grid_to_face_map[grid];
      const IndexRange face = subdiv_ccg.faces[face_index];
      const int corner = grid - face.start();
      if (face.size() == 4) {
        for (int y = 0; y < grid_size; y++) {
          for (int x = 0; x < grid_size; x++) {
            const int element = i * grid_area + CCG_grid_xy_to_index(grid_size, x, y);
            dst[element] = Converter::convert(
                bke::attribute_math::mix4(quad_weights_from_grid(corner, x, y, grid_size_1_inv),
                                          src[face[0]],
                                          src[face[1]],
                                          src[face[2]],
                                          src[face[3]]));
          }
        }
      }
      else {
        const std::array<T, 4> values =
            bke::subdiv::interpolate_corner_data_for_subdivided_irregular_face<T>(face, grid, src);
        for (int y = 0; y < grid_size; y++) {
          for (int x = 0; x < grid_size; x++) {
            const int element = i * grid_area + CCG_grid_xy_to_index(grid_size, x, y);
            dst[element] = Converter::convert(bke::attribute_math::mix4(
                quad_weights_from_irregular_corner(x, y, grid_size_1_inv),
                values[0],
                values[1],
                values[2],
                values[3]));
          }
        }
      }
    }
  });
}

BLI_NOINLINE static void calc_generic_corner_attribute_grids(
    const Object &object,
    const OrigMeshData &orig_mesh_data,
    const BitSpan &use_flat_layout,
    const IndexMask &node_mask,
    const StringRef name,
    const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
  const GVArraySpan attr = *attributes.lookup(name);

  node_mask.foreach_index(
      [&](const int i) {
        bke::attribute_math::to_static_type(attr.type(), [&]<typename T>() {
          if constexpr (!std::is_void_v<typename AttributeConverter<T>::VBOType>) {
            if (use_flat_layout[i]) {
              interpolate_corner_data_for_flat_layout<T>(
                  subdiv_ccg, nodes[i].grids(), attr.typed<T>(), *vbos[i]);
            }
            else {
              interpolate_corner_data_for_standard_layout<T>(
                  subdiv_ccg, nodes[i].grids(), attr.typed<T>(), *vbos[i]);
            }
          }
        });
      },
      exec_mode::grain_size(1));
}

template<typename T>
static void fill_face_data_grids(const SubdivCCG &subdiv_ccg,
                                 const bool use_flat_layout,
                                 const Span<int> grids,
                                 const Span<T> src,
                                 gpu::VertBuf &vbo)
{
  using Converter = AttributeConverter<T>;
  using VBOType = typename Converter::VBOType;

  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int verts_per_grid = use_flat_layout ? (key.grid_size - 1) * (key.grid_size - 1) * 4 :
                                               key.grid_area;
  VBOType *dst = vbo.data<VBOType>().data();
  for (const int i : grids.index_range()) {
    const int face_index = subdiv_ccg.grid_to_face_map[grids[i]];
    std::fill_n(dst, verts_per_grid, Converter::convert(src[face_index]));
    dst += verts_per_grid;
  }
}

BLI_NOINLINE static void fill_generic_face_attribute_grids(const Object &object,
                                                           const OrigMeshData &orig_mesh_data,
                                                           const BitSpan &use_flat_layout,
                                                           const IndexMask &node_mask,
                                                           const StringRef name,
                                                           const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
  const GVArraySpan attr = *attributes.lookup(name);

  node_mask.foreach_index(
      [&](const int i) {
        bke::attribute_math::to_static_type(attr.type(), [&]<typename T>() {
          if constexpr (!std::is_void_v<typename AttributeConverter<T>::VBOType>) {
            fill_face_data_grids<T>(
                subdiv_ccg, use_flat_layout[i], nodes[i].grids(), attr.typed<T>(), *vbos[i]);
          }
        });
      },
      exec_mode::grain_size(1));
}

BLI_NOINLINE static void update_generic_attribute_grids(const Object &object,
                                                        const OrigMeshData &orig_mesh_data,
                                                        const BitSpan use_flat_layout,
                                                        const IndexMask &node_mask,
                                                        const StringRef name,
                                                        const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
  const bke::GAttributeReader attr = attributes.lookup(name);
  if (attr.domain == bke::AttrDomain::Edge) {
    return;
  }

  if (!attr) {
    ensure_vbos_allocated_grids(object,
                                attribute_format(orig_mesh_data, "Dummy", bke::AttrType::Float3),
                                use_flat_layout,
                                node_mask,
                                vbos);
    node_mask.foreach_index([&](const int i) { vbos[i]->data<float3>().fill(float3(0.0f)); },
                            exec_mode::grain_size(1));
    return;
  }

  const bke::AttrType data_type = bke::cpp_type_to_attribute_type(attr.varray.type());

  if (attr.domain == bke::AttrDomain::Corner && data_type == bke::AttrType::Float2) {
    fill_uvs_grids(object, orig_mesh_data, use_flat_layout, node_mask, name, vbos);
    return;
  }

  switch (attr.domain) {
    case bke::AttrDomain::Point:
      ensure_vbos_allocated_grids(object,
                                  attribute_format(orig_mesh_data, name, data_type),
                                  use_flat_layout,
                                  node_mask,
                                  vbos);
      calc_generic_vert_attribute_grids(
          object, orig_mesh_data, use_flat_layout, node_mask, name, vbos);
      break;
    case bke::AttrDomain::Corner:
      ensure_vbos_allocated_grids(object,
                                  attribute_format(orig_mesh_data, name, data_type),
                                  use_flat_layout,
                                  node_mask,
                                  vbos);
      calc_generic_corner_attribute_grids(
          object, orig_mesh_data, use_flat_layout, node_mask, name, vbos);
      break;
    case bke::AttrDomain::Face:
      ensure_vbos_allocated_grids(object,
                                  attribute_format(orig_mesh_data, name, data_type),
                                  use_flat_layout,
                                  node_mask,
                                  vbos);
      fill_generic_face_attribute_grids(
          object, orig_mesh_data, use_flat_layout, node_mask, name, vbos);
      break;
    default:
      BLI_assert_unreachable();
  }
}

BLI_NOINLINE static void update_positions_bmesh(const Object &object,
                                                const IndexMask &node_mask,
                                                const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
  ensure_vbos_allocated_bmesh(object, position_format(), node_mask, vbos);
  node_mask.foreach_index(
      [&](const int i) {
        float3 *data = vbos[i]->data<float3>().data();
        for (const BMFace *face :
             BKE_pbvh_bmesh_node_faces(&const_cast<bke::pbvh::BMeshNode &>(nodes[i])))
        {
          if (BM_elem_flag_test(face, BM_ELEM_HIDDEN)) {
            continue;
          }
          const BMLoop *l = face->l_first;
          *data = l->prev->v->co;
          data++;
          *data = l->v->co;
          data++;
          *data = l->next->v->co;
          data++;
        }
      },
      exec_mode::grain_size(1));
}

BLI_NOINLINE static void update_normals_bmesh(const Object &object,
                                              const IndexMask &node_mask,
                                              const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
  ensure_vbos_allocated_bmesh(object, normal_format(), node_mask, vbos);
  node_mask.foreach_index(
      [&](const int i) {
        short4 *data = vbos[i]->data<short4>().data();
        for (const BMFace *face :
             BKE_pbvh_bmesh_node_faces(&const_cast<bke::pbvh::BMeshNode &>(nodes[i])))
        {
          if (BM_elem_flag_test(face, BM_ELEM_HIDDEN)) {
            continue;
          }
          if (BM_elem_flag_test(face, BM_ELEM_SMOOTH)) {
            const BMLoop *l = face->l_first;
            *data = normal_float_to_short(l->prev->v->no);
            data++;
            *data = normal_float_to_short(l->v->no);
            data++;
            *data = normal_float_to_short(l->next->v->no);
            data++;
          }
          else {
            std::fill_n(data, 3, normal_float_to_short(face->no));
            data += 3;
          }
        }
      },
      exec_mode::grain_size(1));
}

BLI_NOINLINE static void update_masks_bmesh(const Object &object,
                                            const IndexMask &node_mask,
                                            const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
  const BMesh &bm = *object.runtime->sculpt_session->bm;
  const int cd_offset = CustomData_get_offset_named(&bm.vdata, CD_PROP_FLOAT, ".sculpt_mask");
  ensure_vbos_allocated_bmesh(object, mask_format(), node_mask, vbos);
  if (cd_offset != -1) {
    node_mask.foreach_index(
        [&](const int i) {
          float *data = vbos[i]->data<float>().data();
          for (const BMFace *face :
               BKE_pbvh_bmesh_node_faces(&const_cast<bke::pbvh::BMeshNode &>(nodes[i])))
          {
            if (BM_elem_flag_test(face, BM_ELEM_HIDDEN)) {
              continue;
            }
            const BMLoop *l = face->l_first;
            *data = bmesh_cd_vert_get<float>(*l->prev->v, cd_offset);
            data++;
            *data = bmesh_cd_vert_get<float>(*l->v, cd_offset);
            data++;
            *data = bmesh_cd_vert_get<float>(*l->next->v, cd_offset);
            data++;
          }
        },
        exec_mode::grain_size(1));
  }
  else {
    node_mask.foreach_index([&](const int i) { vbos[i]->data<float>().fill(0.0f); },
                            exec_mode::grain_size(64));
  }
}

BLI_NOINLINE static void update_face_sets_bmesh(const Object &object,
                                                const OrigMeshData &orig_mesh_data,
                                                const IndexMask &node_mask,
                                                const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
  const BMesh &bm = *object.runtime->sculpt_session->bm;
  const int color_default = orig_mesh_data.face_set_default;
  const int color_seed = orig_mesh_data.face_set_seed;
  const int offset = CustomData_get_offset_named(&bm.pdata, CD_PROP_INT32, ".sculpt_face_set");
  ensure_vbos_allocated_bmesh(object, face_set_format(), node_mask, vbos);
  if (offset != -1) {
    node_mask.foreach_index(
        [&](const int i) {
          uchar4 *data = vbos[i]->data<uchar4>().data();
          for (const BMFace *face :
               BKE_pbvh_bmesh_node_faces(&const_cast<bke::pbvh::BMeshNode &>(nodes[i])))
          {
            if (BM_elem_flag_test(face, BM_ELEM_HIDDEN)) {
              continue;
            }
            uchar4 color{UCHAR_MAX};
            const int fset = bmesh_cd_face_get<int>(*face, offset);
            if (fset != color_default) {
              BKE_paint_face_set_overlay_color_get(fset, color_seed, color);
            }
            std::fill_n(data, 3, color);
            data += 3;
          }
        },
        exec_mode::grain_size(1));
  }
  else {
    node_mask.foreach_index([&](const int i) { vbos[i]->data<uchar4>().fill(uchar4(255)); },
                            exec_mode::grain_size(64));
  }
}

BLI_NOINLINE static void update_generic_attribute_bmesh(const Object &object,
                                                        const OrigMeshData &orig_mesh_data,
                                                        const IndexMask &node_mask,
                                                        const StringRef name,
                                                        const MutableSpan<gpu::VertBufPtr> vbos)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
  const BMesh &bm = *object.runtime->sculpt_session->bm;
  const BMDataLayerLookup attr = BM_data_layer_lookup(bm, name);
  if (attr.domain == bke::AttrDomain::Edge) {
    return;
  }

  if (!attr) {
    ensure_vbos_allocated_bmesh(
        object, attribute_format(orig_mesh_data, name, bke::AttrType::Float3), node_mask, vbos);
    node_mask.foreach_index([&](const int i) { vbos[i]->data<float3>().fill(float3(0.0f)); },
                            exec_mode::grain_size(1));
    return;
  }

  ensure_vbos_allocated_bmesh(
      object, attribute_format(orig_mesh_data, name, attr.type), node_mask, vbos);
  node_mask.foreach_index(
      [&](const int i) {
        bke::attribute_math::to_static_type(attr.type, [&]<typename T>() {
          const auto &faces = BKE_pbvh_bmesh_node_faces(
              &const_cast<bke::pbvh::BMeshNode &>(nodes[i]));
          if constexpr (!std::is_void_v<typename AttributeConverter<T>::VBOType>) {
            switch (attr.domain) {
              case bke::AttrDomain::Point:
                extract_data_vert_bmesh<T>(faces, attr.offset, *vbos[i]);
                break;
              case bke::AttrDomain::Face:
                extract_data_face_bmesh<T>(faces, attr.offset, *vbos[i]);
                break;
              case bke::AttrDomain::Corner:
                extract_data_corner_bmesh<T>(faces, attr.offset, *vbos[i]);
                break;
              default:
                BLI_assert_unreachable();
            }
          }
        });
      },
      exec_mode::grain_size(1));
}

static gpu::IndexBufPtr create_lines_index_faces(const OffsetIndices<int> faces,
                                                 const Span<bool> hide_poly,
                                                 const Span<int> face_indices)
{
  int corners_count = 0;
  for (const int face : face_indices) {
    if (!hide_poly.is_empty() && hide_poly[face]) {
      continue;
    }
    corners_count += faces[face].size();
  }

  GPUIndexBufBuilder builder;
  GPU_indexbuf_init(&builder, GPU_PRIM_LINES, corners_count, INT_MAX);
  MutableSpan<uint2> data = GPU_indexbuf_get_data(&builder).cast<uint2>();

  int node_corner_offset = 0;
  int line_index = 0;
  for (const int face_index : face_indices) {
    const int face_size = faces[face_index].size();
    if (!hide_poly.is_empty() && hide_poly[face_index]) {
      node_corner_offset += face_size;
      continue;
    }
    for (const int i : IndexRange(face_size)) {
      const int next = (i == face_size - 1) ? 0 : i + 1;
      data[line_index] = uint2(i, next) + node_corner_offset;
      line_index++;
    }

    node_corner_offset += face_size;
  }

  return gpu::IndexBufPtr(GPU_indexbuf_build_ex(&builder, 0, node_corner_offset, false));
}

static gpu::IndexBufPtr create_lines_index_bmesh(const Set<BMFace *, 0> &faces,
                                                 const int visible_faces_num)
{
  GPUIndexBufBuilder builder;
  GPU_indexbuf_init(&builder, GPU_PRIM_LINES, visible_faces_num * 3, INT_MAX);

  MutableSpan<uint2> data = GPU_indexbuf_get_data(&builder).cast<uint2>();

  int line_index = 0;
  int vert_index = 0;

  for (const BMFace *face : faces) {
    if (BM_elem_flag_test(face, BM_ELEM_HIDDEN)) {
      continue;
    }

    data[line_index] = uint2(vert_index, vert_index + 1);
    line_index++;
    data[line_index] = uint2(vert_index + 1, vert_index + 2);
    line_index++;
    data[line_index] = uint2(vert_index + 2, vert_index);
    line_index++;

    vert_index += 3;
  }

  return gpu::IndexBufPtr(GPU_indexbuf_build_ex(&builder, 0, visible_faces_num * 3, false));
}

static int create_tri_index_grids(const Span<int> grid_indices,
                                  const BitGroupVector<> &grid_hidden,
                                  const int gridsize,
                                  const int skip,
                                  const int totgrid,
                                  const bool absolute,
                                  MutableSpan<uint3> data)
{
  int tri_index = 0;
  uint offset = 0;
  const int grid_vert_len = gridsize * gridsize;
  for (int i = 0; i < totgrid; i++, offset += grid_vert_len) {
    uint v0, v1, v2, v3;
    if (absolute) {
      /* Direct drawing: indices into all the grids' vertices. */
      offset = uint(grid_indices[i]) * uint(grid_vert_len);
    }

    const BoundedBitSpan gh = grid_hidden.is_empty() ? BoundedBitSpan() :
                                                       grid_hidden[grid_indices[i]];

    for (int y = 0; y < gridsize - skip; y += skip) {
      for (int x = 0; x < gridsize - skip; x += skip) {
        /* Skip hidden grid face */
        if (!gh.is_empty() && BKE_paint_is_grid_face_hidden(gh, gridsize, x, y)) {
          continue;
        }
        /* Indices in a Clockwise QUAD disposition. */
        v0 = offset + CCG_grid_xy_to_index(gridsize, x, y);
        v1 = offset + CCG_grid_xy_to_index(gridsize, x + skip, y);
        v2 = offset + CCG_grid_xy_to_index(gridsize, x + skip, y + skip);
        v3 = offset + CCG_grid_xy_to_index(gridsize, x, y + skip);

        data[tri_index] = uint3(v0, v2, v1);
        tri_index++;
        data[tri_index] = uint3(v0, v3, v2);
        tri_index++;
      }
    }
  }

  return tri_index;
}

static int create_tri_index_grids_flat_layout(const Span<int> grid_indices,
                                              const BitGroupVector<> &grid_hidden,
                                              const int gridsize,
                                              const int skip,
                                              const int totgrid,
                                              MutableSpan<uint3> data)
{
  int tri_index = 0;
  int offset = 0;
  const int grid_vert_len = square_uint(gridsize - 1) * 4;
  for (int i = 0; i < totgrid; i++, offset += grid_vert_len) {
    const BoundedBitSpan gh = grid_hidden.is_empty() ? BoundedBitSpan() :
                                                       grid_hidden[grid_indices[i]];

    uint v0, v1, v2, v3;
    for (int y = 0; y < gridsize - skip; y += skip) {
      for (int x = 0; x < gridsize - skip; x += skip) {
        /* Skip hidden grid face */
        if (!gh.is_empty() && BKE_paint_is_grid_face_hidden(gh, gridsize, x, y)) {
          continue;
        }

        v0 = (y * (gridsize - 1) + x) * 4;

        if (skip > 1) {
          v1 = (y * (gridsize - 1) + x + skip - 1) * 4;
          v2 = ((y + skip - 1) * (gridsize - 1) + x + skip - 1) * 4;
          v3 = ((y + skip - 1) * (gridsize - 1) + x) * 4;
        }
        else {
          v1 = v2 = v3 = v0;
        }

        /* VBO data are in a Clockwise QUAD disposition.  Note
         * that vertices might be in different quads if we're
         * building a coarse index buffer.
         */
        v0 += offset;
        v1 += offset + 1;
        v2 += offset + 2;
        v3 += offset + 3;

        data[tri_index] = uint3(v0, v2, v1);
        tri_index++;
        data[tri_index] = uint3(v0, v3, v2);
        tri_index++;
      }
    }
  }
  return tri_index;
}

static void create_lines_index_grids(const Span<int> grid_indices,
                                     int display_gridsize,
                                     const BitGroupVector<> &grid_hidden,
                                     const int gridsize,
                                     const int skip,
                                     const int totgrid,
                                     const bool absolute,
                                     MutableSpan<uint2> data)
{
  int line_index = 0;
  uint offset = 0;
  const int grid_vert_len = gridsize * gridsize;
  for (int i = 0; i < totgrid; i++, offset += grid_vert_len) {
    uint v0, v1, v2, v3;
    bool grid_visible = false;
    if (absolute) {
      /* Direct drawing: indices into all the grids' vertices. */
      offset = uint(grid_indices[i]) * uint(grid_vert_len);
    }

    const BoundedBitSpan gh = grid_hidden.is_empty() ? BoundedBitSpan() :
                                                       grid_hidden[grid_indices[i]];

    for (int y = 0; y < gridsize - skip; y += skip) {
      for (int x = 0; x < gridsize - skip; x += skip) {
        /* Skip hidden grid face */
        if (!gh.is_empty() && BKE_paint_is_grid_face_hidden(gh, gridsize, x, y)) {
          continue;
        }
        /* Indices in a Clockwise QUAD disposition. */
        v0 = offset + CCG_grid_xy_to_index(gridsize, x, y);
        v1 = offset + CCG_grid_xy_to_index(gridsize, x + skip, y);
        v2 = offset + CCG_grid_xy_to_index(gridsize, x + skip, y + skip);
        v3 = offset + CCG_grid_xy_to_index(gridsize, x, y + skip);

        data[line_index] = uint2(v0, v1);
        line_index++;
        data[line_index] = uint2(v0, v3);
        line_index++;

        if (y / skip + 2 == display_gridsize) {
          data[line_index] = uint2(v2, v3);
          line_index++;
        }
        grid_visible = true;
      }

      if (grid_visible) {
        data[line_index] = uint2(v1, v2);
        line_index++;
      }
    }
  }
}

static void create_lines_index_grids_flat_layout(const Span<int> grid_indices,
                                                 int display_gridsize,
                                                 const BitGroupVector<> &grid_hidden,
                                                 const int gridsize,
                                                 const int skip,
                                                 const int totgrid,
                                                 MutableSpan<uint2> data)
{
  int line_index = 0;
  int offset = 0;
  const int grid_vert_len = square_uint(gridsize - 1) * 4;
  for (int i = 0; i < totgrid; i++, offset += grid_vert_len) {
    bool grid_visible = false;
    const BoundedBitSpan gh = grid_hidden.is_empty() ? BoundedBitSpan() :
                                                       grid_hidden[grid_indices[i]];

    uint v0, v1, v2, v3;
    for (int y = 0; y < gridsize - skip; y += skip) {
      for (int x = 0; x < gridsize - skip; x += skip) {
        /* Skip hidden grid face */
        if (!gh.is_empty() && BKE_paint_is_grid_face_hidden(gh, gridsize, x, y)) {
          continue;
        }

        v0 = (y * (gridsize - 1) + x) * 4;

        if (skip > 1) {
          v1 = (y * (gridsize - 1) + x + skip - 1) * 4;
          v2 = ((y + skip - 1) * (gridsize - 1) + x + skip - 1) * 4;
          v3 = ((y + skip - 1) * (gridsize - 1) + x) * 4;
        }
        else {
          v1 = v2 = v3 = v0;
        }

        /* VBO data are in a Clockwise QUAD disposition.  Note
         * that vertices might be in different quads if we're
         * building a coarse index buffer.
         */
        v0 += offset;
        v1 += offset + 1;
        v2 += offset + 2;
        v3 += offset + 3;

        data[line_index] = uint2(v0, v1);
        line_index++;
        data[line_index] = uint2(v0, v3);
        line_index++;

        if (y / skip + 2 == display_gridsize) {
          data[line_index] = uint2(v2, v3);
          line_index++;
        }
        grid_visible = true;
      }

      if (grid_visible) {
        data[line_index] = uint2(v1, v2);
        line_index++;
      }
    }
  }
}

static Array<int> calc_material_indices(const Object &object, const OrigMeshData &orig_mesh_data)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh: {
      const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
      const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
      const bke::AttributeAccessor attributes = mesh.attributes();
      const VArray material_indices = *attributes.lookup<int>("material_index",
                                                              bke::AttrDomain::Face);
      if (!material_indices) {
        return {};
      }
      Array<int> node_materials(nodes.size());
      threading::parallel_for(nodes.index_range(), 64, [&](const IndexRange range) {
        for (const int i : range) {
          const Span<int> face_indices = nodes[i].faces();
          if (face_indices.is_empty()) {
            continue;
          }
          node_materials[i] = material_indices[face_indices.first()];
        }
      });
      return node_materials;
    }
    case bke::pbvh::Type::Grids: {
      const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
      /* Use original mesh data because evaluated mesh is empty. */
      const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
      const VArray material_indices = *attributes.lookup<int>("material_index",
                                                              bke::AttrDomain::Face);
      if (!material_indices) {
        return {};
      }
      Array<int> node_materials(nodes.size());
      const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
      const Span<int> grid_faces = subdiv_ccg.grid_to_face_map;
      threading::parallel_for(nodes.index_range(), 64, [&](const IndexRange range) {
        for (const int i : range) {
          const Span<int> grids = nodes[i].grids();
          if (grids.is_empty()) {
            continue;
          }
          node_materials[i] = material_indices[grid_faces[grids.first()]];
        }
      });
      return node_materials;
    }
    case bke::pbvh::Type::BMesh:
      return {};
  }
  BLI_assert_unreachable();
  return {};
}

/**
 * All the faces of a mesh, or base faces of a multires object, flat shaded (see
 * #pbvh_grids_flat_from_derivatives).
 */
static bool grids_all_faces_sharp(const Object &object, const bke::AttributeAccessor &attributes)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  const bke::pbvh::Tree *pbvh = bke::object::pbvh_get(object);
  if (pbvh == nullptr || !ELEM(pbvh->type(), bke::pbvh::Type::Grids, bke::pbvh::Type::Mesh)) {
    return false;
  }
  const VArray<bool> sharp_faces = *attributes.lookup<bool>("sharp_face", bke::AttrDomain::Face);
  if (!sharp_faces) {
    return false;
  }
  if (const std::optional<bool> single = sharp_faces.get_if_single()) {
    return *single;
  }
  if (sharp_faces.is_span()) {
    /* Called a few times per redraw: a dense mesh has millions of faces (no false byte). */
    const Span<bool> span = sharp_faces.get_internal_span();
    static_assert(sizeof(bool) == 1);
    return std::memchr(span.data(), 0, size_t(span.size())) == nullptr;
  }
  const VArraySpan<bool> span(sharp_faces);
  return std::all_of(span.begin(), span.end(), [](const bool sharp) { return sharp; });
#else
  UNUSED_VARS(object, attributes);
  return false;
#endif
}

static MeshShading mesh_shading(const bke::AttributeAccessor &attributes, Span<bool> *r_sharp)
{
  const VArray<bool> sharp_faces = *attributes.lookup<bool>("sharp_face", bke::AttrDomain::Face);
  if (!sharp_faces) {
    return MeshShading::Smooth;
  }
  if (const std::optional<bool> single = sharp_faces.get_if_single()) {
    return *single ? MeshShading::Flat : MeshShading::Smooth;
  }
  if (!sharp_faces.is_span()) {
    return MeshShading::Unsupported;
  }
  const Span<bool> span = sharp_faces.get_internal_span();
  static_assert(sizeof(bool) == 1);
  if (std::memchr(span.data(), 0, size_t(span.size())) == nullptr) {
    return MeshShading::Flat;
  }
  if (r_sharp) {
    *r_sharp = span;
  }
  return MeshShading::Mixed;
}

}  // namespace draw::pbvh

namespace draw {

bool pbvh_grids_flat_from_derivatives(const Object &object)
{
  const Object &object_orig = *DEG_get_original(&object);
  if (object_orig.type != OB_MESH || !object.runtime->sculpt_session) {
    return false;
  }
  const Mesh &mesh = *id_cast<const Mesh *>(object_orig.data);
  return pbvh::grids_all_faces_sharp(object, mesh.attributes());
}

}  // namespace draw

namespace draw::pbvh {

static BitVector<> calc_use_flat_layout(const Object &object, const OrigMeshData &orig_mesh_data)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh:
      /* NOTE: Theoretically it would be possible to used vertex indexed buffers if there are no
       * face corner attributes, sharp faces, or face sets. */
      return {};
    case bke::pbvh::Type::Grids: {
      const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
      const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
      if (grids_all_faces_sharp(object, attributes)) {
        /* Shared vertices; the engines make the flat normals (#pbvh_grids_flat_from_derivatives). */
        return BitVector<>(nodes.size(), false);
      }
      const VArraySpan sharp_faces = *attributes.lookup<bool>("sharp_face", bke::AttrDomain::Face);
      if (sharp_faces.is_empty()) {
        return BitVector<>(nodes.size(), false);
      }

      const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
      const Span<int> grid_to_face_map = subdiv_ccg.grid_to_face_map;

      /* Use boolean array instead of #BitVector for parallelized writing. */
      Array<bool> use_flat_layout(nodes.size());
      threading::parallel_for(nodes.index_range(), 4, [&](const IndexRange range) {
        for (const int i : range) {
          const Span<int> grids = nodes[i].grids();
          if (grids.is_empty()) {
            continue;
          }
          use_flat_layout[i] = std::any_of(grids.begin(), grids.end(), [&](const int grid) {
            return sharp_faces[grid_to_face_map[grid]];
          });
        }
      });
      return BitVector<>(use_flat_layout);
    }
    case bke::pbvh::Type::BMesh:
      return {};
  }
  BLI_assert_unreachable();
  return {};
}

static gpu::IndexBufPtr create_tri_index_mesh(const OffsetIndices<int> faces,
                                              const Span<int3> corner_tris,
                                              const Span<bool> hide_poly,
                                              const bke::pbvh::MeshNode &node)
{
  const Span<int> face_indices = node.faces();
  int tris_num = 0;
  if (hide_poly.is_empty()) {
    tris_num = poly_to_tri_count(face_indices.size(), node.corners_num());
  }
  else {
    for (const int face : face_indices) {
      if (hide_poly[face]) {
        continue;
      }
      tris_num += bke::mesh::face_triangles_num(faces[face].size());
    }
  }

  GPUIndexBufBuilder builder;
  GPU_indexbuf_init(&builder, GPU_PRIM_TRIS, tris_num, INT_MAX);
  MutableSpan<uint3> data = GPU_indexbuf_get_data(&builder).cast<uint3>();

  int tri_index = 0;
  int node_corner_offset = 0;
  for (const int face_index : face_indices) {
    const IndexRange face = faces[face_index];
    if (!hide_poly.is_empty() && hide_poly[face_index]) {
      node_corner_offset += face.size();
      continue;
    }
    for (const int3 &tri : corner_tris.slice(bke::mesh::face_triangles_range(faces, face_index))) {
      for (int i : IndexRange(3)) {
        const int corner = tri[i];
        const int index_in_face = corner - face.first();
        data[tri_index][i] = node_corner_offset + index_in_face;
      }
      tri_index++;
    }
    node_corner_offset += face.size();
  }

  return gpu::IndexBufPtr(GPU_indexbuf_build_ex(&builder, 0, node_corner_offset, false));
}

/**
 * The grid level drawn for "fast navigate". Blender draws the base level (0); on iPad high levels
 * draw one level down instead (4x fewer vertices, quads still about 2-3 pixels at usual zooms),
 * since the view moves without the Fast Navigate option there (see `draw_sculpt.cc`).
 */
static int coarse_display_level(const CCGKey &key)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  return std::max(key.level - 2, 0);
#else
  UNUSED_VARS(key);
  return 0;
#endif
}

/** The smallest and largest index used (0 and 0 when there are none). */
static uint2 index_range(const Span<uint> indices)
{
  if (indices.is_empty()) {
    return uint2(0);
  }
  uint2 range(UINT_MAX, 0);
  for (const uint index : indices) {
    range.x = std::min(range.x, index);
    range.y = std::max(range.y, index);
  }
  return range;
}

static gpu::IndexBufPtr create_tri_index_grids(const CCGKey &key,
                                               const BitGroupVector<> &grid_hidden,
                                               const bool do_coarse,
                                               const Span<int> grid_indices,
                                               const bool use_flat_layout,
                                               const bool absolute = false)
{
  int gridsize = key.grid_size;
  int display_gridsize = gridsize;
  int totgrid = grid_indices.size();
  int skip = 1;

  const int display_level = do_coarse ? coarse_display_level(key) : key.level;

  if (display_level < key.level) {
    display_gridsize = (1 << display_level) + 1;
    skip = 1 << (key.level - display_level - 1);
  }

  uint visible_quad_len = bke::pbvh::count_grid_quads(
      grid_hidden, grid_indices, key.grid_size, display_gridsize);

  GPUIndexBufBuilder builder;
  GPU_indexbuf_init(&builder, GPU_PRIM_TRIS, 2 * visible_quad_len, INT_MAX);

  MutableSpan<uint3> data = GPU_indexbuf_get_data(&builder).cast<uint3>();

  int tri_count;
  if (use_flat_layout) {
    tri_count = create_tri_index_grids_flat_layout(
        grid_indices, grid_hidden, gridsize, skip, totgrid, data);
  }
  else {
    tri_count = create_tri_index_grids(
        grid_indices, grid_hidden, gridsize, skip, totgrid, absolute, data);
  }

  builder.index_len = tri_count * 3;
  builder.index_min = 0;
  builder.index_max = 6 * visible_quad_len;
  if (absolute) {
    /* The real range: the index buffer is made 16 bit (with a base vertex) where it fits. */
    const uint2 range = index_range(data.take_front(tri_count).cast<uint>());
    builder.index_min = range.x;
    builder.index_max = range.y;
  }
  builder.uses_restart_indices = false;
  gpu::IndexBufPtr result = gpu::IndexBufPtr(GPU_indexbuf_calloc());
  GPU_indexbuf_build_in_place(&builder, result.get());
  return result;
}

static gpu::IndexBufPtr create_lines_index_grids(const CCGKey &key,
                                                 const BitGroupVector<> &grid_hidden,
                                                 const bool do_coarse,
                                                 const Span<int> grid_indices,
                                                 const bool use_flat_layout,
                                                 const bool absolute = false)
{
  int gridsize = key.grid_size;
  int display_gridsize = gridsize;
  int totgrid = grid_indices.size();
  int skip = 1;

  const int display_level = do_coarse ? coarse_display_level(key) : key.level;

  if (display_level < key.level) {
    display_gridsize = (1 << display_level) + 1;
    skip = 1 << (key.level - display_level - 1);
  }

  GPUIndexBufBuilder builder;
  GPU_indexbuf_init(
      &builder, GPU_PRIM_LINES, 2 * totgrid * display_gridsize * (display_gridsize - 1), INT_MAX);

  MutableSpan<uint2> data = GPU_indexbuf_get_data(&builder).cast<uint2>();
  /* The buffer might contain hidden elements which are not initialized but still accounted. We
   * don't count them to skip from allocation, so must fill that gaps by 0 to hide redundant edges.
   */
  data.fill(uint2(0));

  if (use_flat_layout) {
    create_lines_index_grids_flat_layout(
        grid_indices, display_gridsize, grid_hidden, gridsize, skip, totgrid, data);
  }
  else {
    if (absolute && totgrid > 0) {
      /* Unused lines on the node's first vertex (zero length, like vertex 0 otherwise). */
      data.fill(uint2(uint(grid_indices[0]) * uint(key.grid_area)));
    }
    create_lines_index_grids(
        grid_indices, display_gridsize, grid_hidden, gridsize, skip, totgrid, absolute, data);
  }

  if (absolute) {
    const uint2 range = index_range(data.cast<uint>());
    return gpu::IndexBufPtr(GPU_indexbuf_build_ex(&builder, range.x, range.y, false));
  }
  return gpu::IndexBufPtr(GPU_indexbuf_build_ex(
      &builder, 0, 2 * totgrid * display_gridsize * (display_gridsize - 1), false));
}

/** Direct drawing: a mesh node's visible triangles as indices of the mesh's vertices. */
static gpu::IndexBufPtr create_tri_index_mesh_direct(const OffsetIndices<int> faces,
                                                     const Span<int3> corner_tris,
                                                     const Span<int> corner_verts,
                                                     const Span<bool> hide_poly,
                                                     const bke::pbvh::MeshNode &node)
{
  const Span<int> face_indices = node.faces();
  int tris_num = 0;
  for (const int face : face_indices) {
    if (!hide_poly.is_empty() && hide_poly[face]) {
      continue;
    }
    tris_num += bke::mesh::face_triangles_num(faces[face].size());
  }

  GPUIndexBufBuilder builder;
  GPU_indexbuf_init(&builder, GPU_PRIM_TRIS, tris_num, INT_MAX);
  MutableSpan<uint3> data = GPU_indexbuf_get_data(&builder).cast<uint3>();

  int tri_index = 0;
  for (const int face_index : face_indices) {
    if (!hide_poly.is_empty() && hide_poly[face_index]) {
      continue;
    }
    for (const int3 &tri : corner_tris.slice(bke::mesh::face_triangles_range(faces, face_index))) {
      data[tri_index] = uint3(
          corner_verts[tri[0]], corner_verts[tri[1]], corner_verts[tri[2]]);
      tri_index++;
    }
  }

  const uint2 range = index_range(data.take_front(tri_index).cast<uint>());
  return gpu::IndexBufPtr(GPU_indexbuf_build_ex(&builder, range.x, range.y, false));
}

/** Direct drawing: a mesh node's visible face edges as indices of the mesh's vertices. */
static gpu::IndexBufPtr create_lines_index_mesh_direct(const OffsetIndices<int> faces,
                                                       const Span<int> corner_verts,
                                                       const Span<bool> hide_poly,
                                                       const Span<int> face_indices)
{
  int corners_count = 0;
  for (const int face : face_indices) {
    if (!hide_poly.is_empty() && hide_poly[face]) {
      continue;
    }
    corners_count += faces[face].size();
  }

  GPUIndexBufBuilder builder;
  GPU_indexbuf_init(&builder, GPU_PRIM_LINES, corners_count, INT_MAX);
  MutableSpan<uint2> data = GPU_indexbuf_get_data(&builder).cast<uint2>();

  int line_index = 0;
  for (const int face_index : face_indices) {
    if (!hide_poly.is_empty() && hide_poly[face_index]) {
      continue;
    }
    const Span<int> verts = corner_verts.slice(faces[face_index]);
    for (const int i : verts.index_range()) {
      const int next = (i == verts.size() - 1) ? 0 : i + 1;
      data[line_index] = uint2(verts[i], verts[next]);
      line_index++;
    }
  }

  const uint2 range = index_range(data.take_front(line_index).cast<uint>());
  return gpu::IndexBufPtr(GPU_indexbuf_build_ex(&builder, range.x, range.y, false));
}

Span<gpu::IndexBufPtr> DrawCacheImpl::ensure_lines_indices(const Object &object,
                                                           const OrigMeshData &orig_mesh_data,
                                                           const IndexMask &node_mask,
                                                           const bool coarse)
{
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  Vector<gpu::IndexBufPtr> &ibos = coarse ? lines_ibos_coarse_ : lines_ibos_;
  ibos.resize(pbvh.nodes_num());

  IndexMaskMemory memory;
  const IndexMask nodes_to_calculate = IndexMask::from_predicate(
      node_mask, memory, [&](const int i) { return !ibos[i]; });

  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh: {
      const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
      const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
      const OffsetIndices<int> faces = mesh.faces();
      const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
      const VArraySpan hide_poly = *attributes.lookup<bool>(".hide_poly", bke::AttrDomain::Face);
      nodes_to_calculate.foreach_index(
          [&](const int i) {
            ibos[i] = create_lines_index_faces(faces, hide_poly, nodes[i].faces());
          },
          exec_mode::grain_size(1));
      break;
    }
    case bke::pbvh::Type::Grids: {
      const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
      nodes_to_calculate.foreach_index(
          [&](const int i) {
            const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
            const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
            ibos[i] = create_lines_index_grids(
                key, subdiv_ccg.grid_hidden, coarse, nodes[i].grids(), use_flat_layout_[i]);
          },
          exec_mode::grain_size(1));
      break;
    }
    case bke::pbvh::Type::BMesh: {
      const Span<bke::pbvh::BMeshNode> nodes = pbvh.nodes<bke::pbvh::BMeshNode>();
      nodes_to_calculate.foreach_index(
          [&](const int i) {
            const Set<BMFace *, 0> &faces = BKE_pbvh_bmesh_node_faces(
                &const_cast<bke::pbvh::BMeshNode &>(nodes[i]));
            const int visible_faces_num = count_visible_tris_bmesh(faces);
            ibos[i] = create_lines_index_bmesh(faces, visible_faces_num);
          },
          exec_mode::grain_size(1));
      break;
    }
  }

  return ibos;
}

bool DrawCacheImpl::ensure_direct_array(DirectArray &array,
                                        const GPUVertFormat &format,
                                        const void *data,
                                        const int64_t len)
{
  if (data == nullptr || len <= 0 || len > INT_MAX) {
    return false;
  }
  /* Wrapped again when the array moved, or was freed since (perhaps re-made at the same place). */
  if (array.vbo && array.data == data && array.len == len &&
      !GPU_vertbuf_host_memory_freed(*array.vbo))
  {
    return true;
  }
  if (!array.vbo) {
    array.vbo = gpu::VertBufPtr(GPU_vertbuf_create_with_format(format));
  }
  /* The same vertex buffer re-pointed when the array moved: batches using it stay valid. */
  if (!GPU_vertbuf_wrap_host_memory(*array.vbo, data, uint(len))) {
    direct_unsupported_ = true;
    return false;
  }
  array.data = data;
  array.len = len;
  /* -=S=-: steps that write these arrays wait for frames still reading them (12-07). */
  bke::pbvh::set_direct_draw_wait(GPU_vertbuf_host_memory_write_wait);
  return true;
}

void DrawCacheImpl::ensure_direct_face_set_colors(const Object &object,
                                                  const OrigMeshData &orig_mesh_data,
                                                  const int64_t verts_num)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const VArray<int> face_sets = *orig_mesh_data.attributes.lookup<int>(".sculpt_face_set",
                                                                       bke::AttrDomain::Face);
  if (!face_sets || pbvh.type() != bke::pbvh::Type::Grids) {
    /* No face sets (meshes with face sets use the per-node buffers): white. */
    if (direct_face_set_colors_.size() != verts_num) {
      direct_face_set_colors_ = Array<uchar4>(verts_num, uchar4(UCHAR_MAX));
    }
    direct_face_sets_dirty_.clear_and_shrink();
    return;
  }
  IndexMaskMemory memory;
  IndexMask nodes_to_fill;
  if (direct_face_set_colors_.size() != verts_num) {
    direct_face_set_colors_ = Array<uchar4>(verts_num, uchar4(UCHAR_MAX));
    nodes_to_fill = IndexRange(pbvh.nodes_num());
  }
  else {
    nodes_to_fill = IndexMask::from_bits(
        IndexRange(std::min<int64_t>(direct_face_sets_dirty_.size(), pbvh.nodes_num())),
        direct_face_sets_dirty_,
        memory);
  }
  direct_face_sets_dirty_.clear_and_shrink();
  if (nodes_to_fill.is_empty()) {
    return;
  }
  /* As #fill_face_sets_grids: one color per grid (its base face's face set). */
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int color_default = orig_mesh_data.face_set_default;
  const int color_seed = orig_mesh_data.face_set_seed;
  const Span<int> grid_to_face_map = subdiv_ccg.grid_to_face_map;
  const VArraySpan<int> face_sets_span(face_sets);
  MutableSpan<uchar4> colors = direct_face_set_colors_;
  nodes_to_fill.foreach_index(
      [&](const int i) {
        for (const int grid : nodes[i].grids()) {
          uchar4 color{UCHAR_MAX};
          const int fset = face_sets_span[grid_to_face_map[grid]];
          if (fset != color_default) {
            BKE_paint_face_set_overlay_color_get(fset, color_seed, color);
          }
          colors.slice(bke::ccg::grid_range(key, grid)).fill(color);
        }
      },
      exec_mode::grain_size(1));
}

void DrawCacheImpl::free_direct_tris_batches()
{
  for (Map<uint64_t, MergedEntry> &entries : direct_merged_.values()) {
    for (MergedEntry &entry : entries.values()) {
      GPU_BATCH_DISCARD_SAFE(entry.batch);
    }
  }
  direct_merged_.clear();
  for (MutableSpan<gpu::Batch *> batches : direct_tris_batches_.values()) {
    free_batches(batches, batches.index_range());
  }
}

static const GPUVertFormat &face_normal_tris_format()
{
  static const GPUVertFormat format = GPU_vertformat_from_attribute(
      "fnor", gpu::VertAttrType::SFLOAT_32_32_32_32);
  return format;
}

gpu::VertBuf *DrawCacheImpl::ensure_direct_face_normal_tris(const Object &object,
                                                            const OrigMeshData &orig_mesh_data)
{
  PRF_scope(ProfileCategory::Draw);
  if (direct_mesh_parts_ != 2 || !direct_mesh_tris_) {
    return nullptr;
  }
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  Span<bool> sharp_faces;
  if (mesh_shading(orig_mesh_data.attributes, &sharp_faces) != MeshShading::Mixed ||
      sharp_faces.size() != faces.size())
  {
    return nullptr;
  }
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const int64_t nodes_num = nodes.size();
  const Span<int64_t> offsets = direct_mesh_tri_offsets_;
  if (offsets.size() != 2 * nodes_num + 1) {
    return nullptr;
  }
  const int64_t flat_start = offsets[nodes_num] / 3;
  const int64_t tris_num = offsets.last() / 3 - flat_start;
  const int64_t len = std::max<int64_t>(tris_num, 1);
  DirectFaceNormals &fn = direct_face_normals_;
  if (fn.data == nullptr || fn.capacity < len) {
    this->free_direct_face_normals();
    /* Whole pages, so the GPU buffer wrapping them starts at the data (bound as a storage buffer,
     * which has no offset). */
    constexpr size_t page = 16384;
    const size_t bytes = (size_t(len) * sizeof(float4) + page - 1) / page * page;
    fn.data = static_cast<float4 *>(
        MEM_new_uninitialized_aligned(bytes, page, "sculpt face normals"));
    fn.capacity = int64_t(bytes / sizeof(float4));
    fn.all_dirty = true;
  }
  if (fn.tris != tris_num) {
    fn.all_dirty = true;
  }
  IndexMaskMemory memory;
  IndexMask update;
  if (fn.all_dirty) {
    update = IndexMask(nodes_num);
  }
  else {
    fn.dirty_nodes.resize(std::max<int64_t>(fn.dirty_nodes.size(), nodes_num), false);
    update = IndexMask::from_bits(IndexRange(nodes_num), fn.dirty_nodes, memory);
  }
  if (!update.is_empty()) {
    const Span<float3> face_normals = bke::pbvh::face_normals_eval_from_eval(object);
    const VArraySpan hide_poly = *orig_mesh_data.attributes.lookup<bool>(".hide_poly",
                                                                         bke::AttrDomain::Face);
    float4 *data = fn.data;
    /* The flat part's triangles in the index buffer's order (as #ensure_direct_face_color_tris),
     * each with the value the vertex fetch makes of the per-node buffers' normal: signed 16-bit
     * normalized, `max(c / 32767, -1)`. */
    update.foreach_index(
        [&](const int i) {
      int64_t tri = offsets[nodes_num + i] / 3 - flat_start;
      for (const int face : nodes[i].faces()) {
        if (!hide_poly.is_empty() && hide_poly[face]) {
          continue;
        }
        if (!sharp_faces[face]) {
          continue;
        }
        const short4 n = normal_float_to_short(face_normals[face]);
        const float4 value(std::max(float(n.x) / 32767.0f, -1.0f),
                           std::max(float(n.y) / 32767.0f, -1.0f),
                           std::max(float(n.z) / 32767.0f, -1.0f),
                           0.0f);
        const int tris = bke::mesh::face_triangles_num(faces[face].size());
        std::fill_n(data + tri, tris, value);
        tri += tris;
      }
        },
        exec_mode::grain_size(16));
  }
  fn.tris = tris_num;
  fn.all_dirty = false;
  fn.dirty_nodes.fill(false);
  if (!this->ensure_direct_array(fn.array, face_normal_tris_format(), fn.data, len)) {
    return nullptr;
  }
  return fn.array.vbo.get();
}

gpu::StorageBuf *DrawCacheImpl::ensure_direct_face_color_tris(const Object &object,
                                                              const OrigMeshData &orig_mesh_data,
                                                              const StringRef name)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::GAttributeReader attr = orig_mesh_data.attributes.lookup(name);
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  if (!attr || attr.domain != bke::AttrDomain::Face || attr.varray.size() != faces.size() ||
      !direct_mesh_tris_)
  {
    return nullptr;
  }
  const bool is_float = attr.varray.type().is<ColorGeometry4f>();
  if (!is_float && !attr.varray.type().is<ColorGeometry4b>()) {
    return nullptr;
  }
  const void *src = attr.varray.is_span() ? attr.varray.get_internal_span().data() : nullptr;
  const int64_t tris_num = direct_mesh_tri_offsets_.last() / 3;
  DirectFaceColors &fc = direct_face_colors_;
  if (fc.buf && !fc.dirty && fc.name == name && src != nullptr && fc.src == src &&
      fc.tris == tris_num)
  {
    return fc.buf;
  }
  const int parts = direct_mesh_parts_;
  Span<bool> sharp_faces;
  if (parts == 2 && (mesh_shading(orig_mesh_data.attributes, &sharp_faces) != MeshShading::Mixed ||
                     sharp_faces.size() != faces.size()))
  {
    return nullptr;
  }
  /* The values the per-node buffers give each corner of the face (#extract_data_face_mesh), as
   * the vertex fetch reads them: float colors as they are, byte colors as 16-bit linear. */
  Array<float4> face_values(faces.size());
  if (is_float) {
    const VArraySpan<ColorGeometry4f> values(attr.varray.typed<ColorGeometry4f>());
    threading::parallel_for(faces.index_range(), 4096, [&](const IndexRange range) {
      for (const int face : range) {
        const ColorGeometry4f &c = values[face];
        face_values[face] = float4(c.r, c.g, c.b, c.a);
      }
    });
  }
  else {
    const VArraySpan<ColorGeometry4b> values(attr.varray.typed<ColorGeometry4b>());
    threading::parallel_for(faces.index_range(), 4096, [&](const IndexRange range) {
      for (const int face : range) {
        const ushort4 c = AttributeConverter<ColorGeometry4b>::convert(values[face]);
        face_values[face] = float4(c.x, c.y, c.z, c.w) / 65535.0f;
      }
    });
  }
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const VArraySpan hide_poly = *orig_mesh_data.attributes.lookup<bool>(".hide_poly",
                                                                       bke::AttrDomain::Face);
  const Span<int64_t> offsets = direct_mesh_tri_offsets_;
  const int64_t nodes_num = nodes.size();
  Array<float4> colors(tris_num);
  /* In the index buffer's order (as #ensure_direct_face_set_tris). */
  threading::parallel_for(IndexRange(parts * nodes_num), 16, [&](const IndexRange range) {
    for (const int64_t node_part : range) {
      const int i = int(node_part % nodes_num);
      const bool flat_part = node_part >= nodes_num;
      int64_t tri = offsets[node_part] / 3;
      for (const int face : nodes[i].faces()) {
        if (!hide_poly.is_empty() && hide_poly[face]) {
          continue;
        }
        if (parts == 2 && sharp_faces[face] != flat_part) {
          continue;
        }
        const int tris = bke::mesh::face_triangles_num(faces[face].size());
        colors.as_mutable_span().slice(tri, tris).fill(face_values[face]);
        tri += tris;
      }
    }
  });
  const size_t size = size_t(std::max<int64_t>(tris_num, 1)) * sizeof(float4);
  if (fc.buf && GPU_storagebuf_usage_size_get(fc.buf) != size) {
    GPU_storagebuf_free(fc.buf);
    fc.buf = nullptr;
  }
  if (!fc.buf) {
    fc.buf = GPU_storagebuf_create_ex(size, nullptr, GPU_USAGE_DYNAMIC, "sculpt face colors");
  }
  if (tris_num > 0) {
    GPU_storagebuf_update(fc.buf, colors.data());
  }
  fc.name = name;
  fc.src = src;
  fc.tris = tris_num;
  fc.dirty = false;
  return fc.buf;
}

gpu::VertBuf *DrawCacheImpl::ensure_direct_generic(const Object &object,
                                                   const OrigMeshData &orig_mesh_data,
                                                   const StringRef name,
                                                   const int64_t elems_num,
                                                   const bke::AttrDomain domain)
{
  PRF_scope(ProfileCategory::Draw);
  /* The point domain for shared vertices; the corner domain (UVs, corner colors) for draws
   * indexed by corner (#direct_corner_tris_). */
  const int64_t verts_num = elems_num;
  const bke::GAttributeReader attr = orig_mesh_data.attributes.lookup(name);
  if (!attr || attr.domain != domain || attr.varray.size() != elems_num) {
    return nullptr;
  }
  const bke::AttrType data_type = bke::cpp_type_to_attribute_type(attr.varray.type());
  /* The same format (and alias names) as the per-node buffers (#update_generic_attribute_mesh). */
  const GPUVertFormat format = attribute_format(orig_mesh_data, name, data_type);
  const std::string key = std::to_string(int(data_type)) +
                          (domain == bke::AttrDomain::Corner ? "C" : "P") +
                          (orig_mesh_data.active_color == name ? "a" : "-") +
                          (orig_mesh_data.default_color == name ? "r" : "-") +
                          (orig_mesh_data.active_uv_map == name ? "A" : "-") +
                          (orig_mesh_data.default_uv_map == name ? "R" : "-");
  std::unique_ptr<DirectGeneric> &generic = direct_generic_.lookup_or_add_cb_as(
      name, []() { return std::make_unique<DirectGeneric>(); });
  if (generic->key != key) {
    if (generic->array.vbo) {
      /* Batches hold the old vertex buffer. */
      this->free_direct_tris_batches();
    }
    generic = std::make_unique<DirectGeneric>();
    generic->key = key;
  }
  DirectGeneric &g = *generic;
  bool ok = false;
  bke::attribute_math::to_static_type(attr.varray.type(), [&]<typename T>() {
    using Converter = AttributeConverter<T>;
    using VBOType = typename Converter::VBOType;
    if constexpr (std::is_void_v<VBOType>) {
      return;
    }
    else if constexpr (std::is_same_v<VBOType, T>) {
      /* The values are the vertex buffer's: the array itself. */
      if (!attr.varray.is_span()) {
        return;
      }
      const GSpan span = attr.varray.get_internal_span();
      ok = this->ensure_direct_array(g.array, format, span.data(), span.size());
    }
    else {
      static_assert(alignof(VBOType) <= alignof(float4));
      const VArray<T> src = attr.varray.typed<T>();
      const void *src_key = src.is_span() ? src.get_internal_span().data() : nullptr;
      const int64_t words = (int64_t(sizeof(VBOType)) * verts_num + 15) / 16;
      const bool all = g.storage.size() != words || g.src != src_key || src_key == nullptr;
      if (g.storage.size() != words) {
        g.storage.reinitialize(words);
      }
      MutableSpan<VBOType> dst(reinterpret_cast<VBOType *>(g.storage.data()), verts_num);
      if (all) {
        threading::parallel_for(IndexRange(verts_num), 4096, [&](const IndexRange range) {
          for (const int64_t vert : range) {
            dst[vert] = Converter::convert(src[vert]);
          }
        });
      }
      else if (!g.dirty.is_empty()) {
        /* Each vertex (and each face, with its corners) is owned by one node; changes tag the
         * nodes owning them. */
        const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
        const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
        const OffsetIndices<int> faces = DRW_object_get_data_for_drawing<Mesh>(object).faces();
        IndexMaskMemory memory;
        const IndexMask dirty = IndexMask::from_bits(
            IndexRange(std::min<int64_t>(g.dirty.size(), nodes.size())), g.dirty, memory);
        dirty.foreach_index(
            [&](const int i) {
              if (domain == bke::AttrDomain::Corner) {
                for (const int face : nodes[i].faces()) {
                  for (const int corner : faces[face]) {
                    if (corner < verts_num) {
                      dst[corner] = Converter::convert(src[corner]);
                    }
                  }
                }
                return;
              }
              for (const int vert : nodes[i].verts()) {
                dst[vert] = Converter::convert(src[vert]);
              }
            },
            exec_mode::grain_size(1));
      }
      g.dirty.clear_and_shrink();
      g.src = src_key;
      ok = this->ensure_direct_array(g.array, format, g.storage.data(), verts_num);
    }
  });
  return ok ? g.array.vbo.get() : nullptr;
}

static const GPUVertFormat &corner_vert_format()
{
  static const GPUVertFormat format = GPU_vertformat_from_attribute(
      "corner_vert", gpu::VertAttrType::SINT_32);
  return format;
}

bool DrawCacheImpl::ensure_direct_corner_tris(const Object &object,
                                              const OrigMeshData &orig_mesh_data)
{
  if (direct_corner_tris_) {
    return true;
  }
  if (!direct_mesh_tris_) {
    return false;
  }
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int3> corner_tris = mesh.corner_tris();
  const VArraySpan hide_poly = *orig_mesh_data.attributes.lookup<bool>(".hide_poly",
                                                                       bke::AttrDomain::Face);
  const int parts = direct_mesh_parts_;
  Span<bool> sharp_faces;
  if (parts == 2 && (mesh_shading(orig_mesh_data.attributes, &sharp_faces) != MeshShading::Mixed ||
                     sharp_faces.size() != faces.size()))
  {
    return false;
  }
  const int64_t nodes_num = nodes.size();
  const Span<int64_t> offsets = direct_mesh_tri_offsets_;
  if (offsets.size() != parts * nodes_num + 1 || offsets.last() <= 0 || mesh.corners_num <= 0) {
    return false;
  }
  /* The same walk as #ensure_direct_tri_indices, with corners for vertices. */
  GPUIndexBufBuilder builder;
  GPU_indexbuf_init(&builder, GPU_PRIM_TRIS, uint(offsets.last() / 3), INT_MAX);
  MutableSpan<uint> data = GPU_indexbuf_get_data(&builder);
  std::atomic<bool> mismatch = false;
  threading::parallel_for(nodes.index_range(), 16, [&](const IndexRange range) {
    for (const int i : range) {
      int64_t index[2] = {offsets[i], parts == 2 ? offsets[nodes_num + i] : 0};
      const int64_t end[2] = {offsets[i + 1], parts == 2 ? offsets[nodes_num + i + 1] : 0};
      for (const int face : nodes[i].faces()) {
        if (!hide_poly.is_empty() && hide_poly[face]) {
          continue;
        }
        const int part = parts == 2 && sharp_faces[face] ? 1 : 0;
        int64_t &dst = index[part];
        for (const int3 &tri : corner_tris.slice(bke::mesh::face_triangles_range(faces, face))) {
          if (dst + 3 > end[part]) {
            mismatch.store(true, std::memory_order_relaxed);
            return;
          }
          data[dst++] = uint(tri[0]);
          data[dst++] = uint(tri[1]);
          data[dst++] = uint(tri[2]);
        }
      }
      if (index[0] != end[0] || (parts == 2 && index[1] != end[1])) {
        mismatch.store(true, std::memory_order_relaxed);
      }
    }
  });
  gpu::IndexBufPtr tris(GPU_indexbuf_build_ex(&builder, 0, uint(mesh.corners_num - 1), false));
  if (mismatch.load()) {
    /* The shared index buffer was made for other visible faces. */
    return false;
  }
  direct_corner_tris_ = std::move(tris);
  return true;
}

Vector<gpu::VertBuf *> DrawCacheImpl::ensure_direct_vbos(const Object &object,
                                                         const OrigMeshData &orig_mesh_data,
                                                         const Span<AttributeRequest> attributes,
                                                         const bool flat_from_derivatives,
                                                         const bool merged,
                                                         const bool lines)
{
  /* The merged draws (#ensure_merged_tris_batches) take face sets per triangle and draw flat
   * and smooth faces apart. */
  const bool face_sets_per_triangle = merged;
#ifdef WITH_APPLE_CROSSPLATFORM
  if (direct_unsupported_ || SHARIT_DEV_SWITCH("direct_draw_off_")) {
    return {};
  }
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const bool grids = pbvh.type() == bke::pbvh::Type::Grids;
  if (!grids && pbvh.type() != bke::pbvh::Type::Mesh) {
    return {};
  }
  bool wants_normals = false;
  for (const AttributeRequest &attr : attributes) {
    const CustomRequest *request = std::get_if<CustomRequest>(&attr);
    if (!request) {
      /* Point domain attributes of dense meshes (see #ensure_direct_generic). */
      if (grids) {
        return {};
      }
      continue;
    }
    wants_normals |= *request == CustomRequest::Normal;
    /* Face sets are per face: exact per vertex for multires grids (one per grid) and when there
     * are none (white). */
    if (*request == CustomRequest::FaceSet && !grids && !face_sets_per_triangle &&
        orig_mesh_data.attributes.contains(".sculpt_face_set"))
    {
      return {};
    }
  }
  /* Shared vertices: smooth shading, or flat shading with the normals from derivatives. */
  if (grids) {
    for (const int64_t i : use_flat_layout_.index_range()) {
      if (use_flat_layout_[i]) {
        return {};
      }
    }
  }
  else if (!lines) {
    /* Flat faces' normals come from derivatives (the engine's, so not for real normals). Without
     * normals the shading doesn't matter, except that the per-node draws can't hold flat and
     * smooth faces apart (#direct_mesh_parts_). */
    switch (mesh_shading(orig_mesh_data.attributes)) {
      case MeshShading::Smooth:
        break;
      case MeshShading::Flat:
        if (wants_normals && !flat_from_derivatives) {
          return {};
        }
        break;
      case MeshShading::Mixed:
        /* Shaded: the flat faces' normals come from a buffer per triangle
         * (#ensure_direct_face_normal_tris; `face_normal_tris_off_` takes derivatives, a few
         * 1/255 off). Exact against the old path, bent quads included; `direct_mixed_shading_off_`
         * sends mixed meshes back to the old path. */
        if (!merged || (wants_normals && (!flat_from_derivatives ||
                                          SHARIT_DEV_SWITCH("direct_mixed_shading_off_"))))
        {
          return {};
        }
        break;
      case MeshShading::Unsupported:
        return {};
    }
  }

  /* A different vertex count (another multires level, say): new index buffers and batches. */
  const int64_t verts_num = grids ? object.runtime->sculpt_session->subdiv_ccg->positions.size() :
                                    bke::pbvh::vert_positions_eval_from_eval(object).size();
  if (verts_num != direct_verts_num_) {
    this->free_direct_mesh_tris();
    for (Vector<gpu::IndexBufPtr> *ibos : {&direct_tris_ibos_,
                                           &direct_tris_ibos_coarse_,
                                           &direct_lines_ibos_,
                                           &direct_lines_ibos_coarse_})
    {
      ibos->clear();
    }
    free_batches(direct_lines_batches_, direct_lines_batches_.index_range());
    free_batches(direct_lines_batches_coarse_, direct_lines_batches_coarse_.index_range());
    for (MutableSpan<gpu::Batch *> batches : direct_tris_batches_.values()) {
      free_batches(batches, batches.index_range());
    }
    direct_verts_num_ = verts_num;
  }

  Vector<gpu::VertBuf *> vbos;
  for (const AttributeRequest &attr : attributes) {
    bool ok = false;
    if (const GenericRequest *name = std::get_if<GenericRequest>(&attr)) {
      gpu::VertBuf *vbo = this->ensure_direct_generic(object, orig_mesh_data, *name, verts_num);
      if (!vbo) {
        return {};
      }
      vbos.append(vbo);
      continue;
    }
    switch (std::get<CustomRequest>(attr)) {
      case CustomRequest::Position: {
        const Span<float3> positions = grids ?
                                           object.runtime->sculpt_session->subdiv_ccg->positions
                                               .as_span() :
                                           bke::pbvh::vert_positions_eval_from_eval(object);
        ok = this->ensure_direct_array(
            direct_positions_, position_format(), positions.data(), positions.size());
        vbos.append(direct_positions_.vbo.get());
        break;
      }
      case CustomRequest::Normal: {
        const Span<float3> normals = grids ?
                                         object.runtime->sculpt_session->subdiv_ccg->normals
                                             .as_span() :
                                         bke::pbvh::vert_normals_eval_from_eval(object);
#ifdef WITH_APPLE_CROSSPLATFORM
        if (!grids && SHARIT_DEV_SWITCH("direct_packed_normals_")) {
          static const GPUVertFormat packed_format = GPU_vertformat_from_attribute(
              "nor", gpu::VertAttrType::SNORM_10_10_10_2);
          if (!direct_packed_normals_ ||
              GPU_vertbuf_get_vertex_len(direct_packed_normals_.get()) != normals.size())
          {
            direct_packed_normals_ = gpu::VertBufPtr(
                GPU_vertbuf_create_with_format(packed_format));
            GPU_vertbuf_data_alloc(*direct_packed_normals_, normals.size());
            direct_packed_normals_dirty_ = true;
          }
          if (direct_packed_normals_dirty_) {
            MutableSpan<int1010102_norm> dst =
                direct_packed_normals_->data<int1010102_norm>();
            threading::parallel_for(normals.index_range(), 8192, [&](const IndexRange range) {
              for (const int64_t i : range) {
                dst[i] = gpu::convert_normal<int1010102_norm>(normals[i]);
              }
            });
            GPU_vertbuf_tag_dirty(direct_packed_normals_.get());
            direct_packed_normals_dirty_ = false;
          }
          vbos.append(direct_packed_normals_.get());
          break;
        }
#endif
        ok = this->ensure_direct_array(
            direct_normals_, direct_normal_format(), normals.data(), normals.size());
        vbos.append(direct_normals_.vbo.get());
        break;
      }
      case CustomRequest::Mask: {
        Span<float> masks;
        if (grids) {
          masks = object.runtime->sculpt_session->subdiv_ccg->masks;
        }
        else {
          const VArray<float> mask = *orig_mesh_data.attributes.lookup<float>(
              ".sculpt_mask", bke::AttrDomain::Point);
          if (mask && !mask.is_span()) {
            return {};
          }
          if (mask) {
            masks = mask.get_internal_span();
          }
        }
        if (masks.is_empty()) {
          /* No mask: zero (allocated when an overlay asks for it). */
          if (direct_zero_masks_.size() != verts_num) {
            direct_zero_masks_ = Array<float>(verts_num, 0.0f);
          }
          masks = direct_zero_masks_;
        }
        ok = this->ensure_direct_array(direct_masks_, mask_format(), masks.data(), masks.size());
        vbos.append(direct_masks_.vbo.get());
        break;
      }
      case CustomRequest::FaceSet: {
        this->ensure_direct_face_set_colors(object, orig_mesh_data, verts_num);
        ok = this->ensure_direct_array(direct_face_sets_,
                                       face_set_format(),
                                       direct_face_set_colors_.data(),
                                       direct_face_set_colors_.size());
        vbos.append(direct_face_sets_.vbo.get());
        break;
      }
    }
    if (!ok) {
      return {};
    }
  }
  /* All the arrays describe the same vertices. */
  for (gpu::VertBuf *vbo : vbos) {
    if (GPU_vertbuf_get_vertex_len(vbo) != GPU_vertbuf_get_vertex_len(vbos.first())) {
      return {};
    }
  }
  return vbos;
#else
  UNUSED_VARS(object, orig_mesh_data, attributes, flat_from_derivatives, merged, lines);
  return {};
#endif
}

Span<gpu::IndexBufPtr> DrawCacheImpl::ensure_direct_tri_indices(const Object &object,
                                                                const OrigMeshData &orig_mesh_data,
                                                                const IndexMask &node_mask,
                                                                const bool coarse)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const bool grids = pbvh.type() == bke::pbvh::Type::Grids;
  Vector<gpu::IndexBufPtr> &ibos = (coarse && grids) ? direct_tris_ibos_coarse_ :
                                                       direct_tris_ibos_;
  ibos.resize(pbvh.nodes_num());
  IndexMaskMemory memory;
  const IndexMask nodes_to_calculate = IndexMask::from_predicate(
      node_mask, memory, [&](const int i) { return !ibos[i]; });
  if (nodes_to_calculate.is_empty()) {
    return ibos;
  }
  if (grids) {
    const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
    const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
    const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
    nodes_to_calculate.foreach_index(
        [&](const int i) {
          ibos[i] = create_tri_index_grids(
              key, subdiv_ccg.grid_hidden, coarse, nodes[i].grids(), false, true);
        },
        exec_mode::grain_size(1));
  }
  else {
    /* All nodes at once, into one buffer (see #direct_mesh_tris_). */
    this->free_direct_mesh_tris();
    ibos.resize(pbvh.nodes_num());
    const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
    const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
    const OffsetIndices<int> faces = mesh.faces();
    const Span<int3> corner_tris = mesh.corner_tris();
    const Span<int> corner_verts = mesh.corner_verts();
    const VArraySpan hide_poly = *orig_mesh_data.attributes.lookup<bool>(".hide_poly",
                                                                         bke::AttrDomain::Face);
    /* Flat and smooth faces: the smooth part, then the flat part (#direct_mesh_parts_). */
    Span<bool> sharp_faces;
    const MeshShading shading = mesh_shading(orig_mesh_data.attributes, &sharp_faces);
    const int parts = shading == MeshShading::Mixed ? 2 : 1;
    const int64_t nodes_num = nodes.size();
    const auto part_of = [&](const int face) { return parts == 2 && sharp_faces[face] ? 1 : 0; };
    Array<int64_t> offsets(parts * nodes_num + 1, 0);
    threading::parallel_for(nodes.index_range(), 64, [&](const IndexRange range) {
      for (const int i : range) {
        int64_t tris[2] = {0, 0};
        for (const int face : nodes[i].faces()) {
          if (hide_poly.is_empty() || !hide_poly[face]) {
            tris[part_of(face)] += bke::mesh::face_triangles_num(faces[face].size());
          }
        }
        for (const int p : IndexRange(parts)) {
          offsets[p * nodes_num + i + 1] = tris[p] * 3;
        }
      }
    });
    for (const int64_t i : IndexRange(parts * nodes_num)) {
      offsets[i + 1] += offsets[i];
    }
    const int64_t indices_num = offsets.last();
    const int64_t verts_num = mesh.verts_num;
    if (indices_num == 0 || indices_num > INT_MAX || verts_num == 0) {
      /* Nothing visible (or too big): per-node buffers. */
      nodes_to_calculate.foreach_index(
          [&](const int i) {
            ibos[i] = create_tri_index_mesh_direct(
                faces, corner_tris, corner_verts, hide_poly, nodes[i]);
          },
          exec_mode::grain_size(1));
      return ibos;
    }
    GPUIndexBufBuilder builder;
    GPU_indexbuf_init(&builder, GPU_PRIM_TRIS, uint(indices_num / 3), INT_MAX);
    MutableSpan<uint> data = GPU_indexbuf_get_data(&builder);
    threading::parallel_for(nodes.index_range(), 16, [&](const IndexRange range) {
      for (const int i : range) {
        int64_t index[2] = {offsets[i], parts == 2 ? offsets[nodes_num + i] : 0};
        for (const int face : nodes[i].faces()) {
          if (!hide_poly.is_empty() && hide_poly[face]) {
            continue;
          }
          int64_t &dst = index[part_of(face)];
          for (const int3 &tri : corner_tris.slice(bke::mesh::face_triangles_range(faces, face))) {
            data[dst++] = uint(corner_verts[tri[0]]);
            data[dst++] = uint(corner_verts[tri[1]]);
            data[dst++] = uint(corner_verts[tri[2]]);
          }
        }
      }
    });
    /* Closed, consistently oriented and outward (see #direct_mesh_closed_). */
    bool closed = hide_poly.is_empty() ||
                  std::none_of(hide_poly.begin(), hide_poly.end(), [](bool h) { return h; });
    if (closed) {
      const Span<int2> edges = mesh.edges();
      const Span<int> corner_edges = mesh.corner_edges();
      Array<int> edge_faces(edges.size(), 0);
      Array<int> edge_sides(edges.size(), 0);
      threading::parallel_for(faces.index_range(), 4096, [&](const IndexRange range) {
        for (const int face : range) {
          for (const int corner : faces[face]) {
            const int edge = corner_edges[corner];
            std::atomic_ref<int>(edge_faces[edge]).fetch_add(1, std::memory_order_relaxed);
            std::atomic_ref<int>(edge_sides[edge])
                .fetch_add(edges[edge][0] == corner_verts[corner] ? 1 : -1,
                           std::memory_order_relaxed);
          }
        }
      });
      for (const int64_t e : edges.index_range()) {
        if ((edge_faces[e] != 0 && edge_faces[e] != 2) || edge_sides[e] != 0) {
          closed = false;
          break;
        }
      }
    }
    if (closed) {
      const Span<float3> positions = bke::pbvh::vert_positions_eval_from_eval(object);
      const double volume = threading::parallel_reduce(
          IndexRange(data.size() / 3),
          4096,
          0.0,
          [&](const IndexRange range, double sum) {
            for (const int64_t t : range) {
              const float3 &a = positions[data[t * 3]];
              const float3 &b = positions[data[t * 3 + 1]];
              const float3 &c = positions[data[t * 3 + 2]];
              sum += double(math::dot(a, math::cross(b, c)));
            }
            return sum;
          },
          std::plus<double>());
      closed = volume > 0.0;
    }
    direct_mesh_closed_ = closed;
    direct_cones_ = {};
    direct_cones_dirty_.clear_and_shrink();
    direct_mesh_tris_ = gpu::IndexBufPtr(
        GPU_indexbuf_build_ex(&builder, 0, uint(verts_num - 1), false));
    /* With 2 parts these hold only the smooth part: only the merged draws, which know the parts,
     * are made then (#ensure_direct_vbos). */
    for (const int i : nodes.index_range()) {
      ibos[i] = gpu::IndexBufPtr(GPU_indexbuf_create_subrange(
          direct_mesh_tris_.get(), uint(offsets[i]), uint(offsets[i + 1] - offsets[i])));
    }
    direct_mesh_tri_offsets_ = std::move(offsets);
    direct_mesh_parts_ = parts;
    direct_mesh_sharp_key_ = parts == 2 ? sharp_faces.data() : nullptr;

  }
  return ibos;
}

/** The skip between grid vertices of coarse index buffers (see #create_tri_index_grids). */
static int grid_coarse_skip(const CCGKey &key)
{
  const int display_level = coarse_display_level(key);
  return display_level < key.level ? 1 << (key.level - display_level - 1) : 1;
}

void DrawCacheImpl::calc_grid_cones(const Object &object, const IndexMask &grids)
{
  PRF_scope(ProfileCategory::Draw);
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<float3> positions = subdiv_ccg.positions;
  const int gs = key.grid_size;
  const int skips[2] = {1, grid_coarse_skip(key)};
  struct Partial {
    float3 sum = float3(0.0f);
    Bounds<float3> bounds = {float3(FLT_MAX), float3(-FLT_MAX)};
  };
  /* One grid at a time, its rows in parallel (a level-10 grid is ~2.5M triangles). */
  grids.foreach_index([&](const int grid) {
    const Span<float3> p = positions.slice(bke::ccg::grid_range(key, grid));
    /* The triangles of rows [y0, y1) as the index buffers draw them, at both skips. */
    const auto foreach_tri = [&](const IndexRange rows, const auto &fn) {
      for (const int skip : skips) {
        for (int y = int(rows.first()); y < int(rows.one_after_last()) && y < gs - skip; y++) {
          if (y % skip != 0) {
            continue;
          }
          for (int x = 0; x < gs - skip; x += skip) {
            const float3 &v0 = p[CCG_grid_xy_to_index(gs, x, y)];
            const float3 &v1 = p[CCG_grid_xy_to_index(gs, x + skip, y)];
            const float3 &v2 = p[CCG_grid_xy_to_index(gs, x + skip, y + skip)];
            const float3 &v3 = p[CCG_grid_xy_to_index(gs, x, y + skip)];
            fn(v0, v2, v1);
            fn(v0, v3, v2);
          }
        }
      }
    };
    const IndexRange all_rows(gs);
    const Partial first = threading::parallel_reduce(
        all_rows,
        32,
        Partial(),
        [&](const IndexRange rows, Partial partial) {
          for (const int64_t y : rows) {
            for (int x = 0; x < gs; x++) {
              const float3 &v = p[CCG_grid_xy_to_index(gs, x, int(y))];
              partial.bounds.min = math::min(partial.bounds.min, v);
              partial.bounds.max = math::max(partial.bounds.max, v);
            }
          }
          foreach_tri(rows, [&](const float3 &a, const float3 &b, const float3 &c) {
            const float3 n = math::cross(b - a, c - a);
            const float len = math::length(n);
            if (len > 1e-30f) {
              partial.sum += n / len;
            }
          });
          return partial;
        },
        [](const Partial &x, const Partial &y) {
          Partial r;
          r.sum = x.sum + y.sum;
          r.bounds = {math::min(x.bounds.min, y.bounds.min), math::max(x.bounds.max, y.bounds.max)};
          return r;
        });
    NodeCone cone;
    const float sum_len = math::length(first.sum);
    if (sum_len > 1e-6f) {
      const float3 axis = first.sum / sum_len;
      const float3 center = (first.bounds.min + first.bounds.max) * 0.5f;
      const float2 second = threading::parallel_reduce(
          all_rows,
          32,
          float2(1.0f, 0.0f),
          [&](const IndexRange rows, float2 partial) {
            for (const int64_t y : rows) {
              for (int x = 0; x < gs; x++) {
                partial.y = std::max(
                    partial.y,
                    math::distance_squared(p[CCG_grid_xy_to_index(gs, x, int(y))], center));
              }
            }
            foreach_tri(rows, [&](const float3 &a, const float3 &b, const float3 &c) {
              const float3 n = math::cross(b - a, c - a);
              const float len = math::length(n);
              if (len > 1e-30f) {
                partial.x = std::min(partial.x, math::dot(n / len, axis));
              }
            });
            return partial;
          },
          [](const float2 &x, const float2 &y) {
            return float2(std::min(x.x, y.x), std::max(x.y, y.y));
          });
      const float min_dot = second.x - 1e-4f;
      if (min_dot > 0.0f) {
        cone.axis = axis;
        cone.cos_angle = min_dot;
        cone.sin_angle = std::sqrt(std::max(0.0f, 1.0f - min_dot * min_dot));
        cone.center = center;
        cone.radius = std::sqrt(second.y) * 1.0001f + 1e-6f;
      }
    }
    grid_cones_[grid] = cone;
  });
}

std::optional<Vector<DrawCache::MergedBatch>> DrawCacheImpl::cull_grids(
    const Object &object,
    const Span<gpu::Batch *> node_batches,
    const IndexMask &visible_nodes,
    const BackfaceCull &cull)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  if (pbvh.type() != bke::pbvh::Type::Grids || SHARIT_DEV_SWITCH("backface_cull_off_")) {
    return std::nullopt;
  }
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  if (!subdiv_ccg.grid_hidden.is_empty()) {
    return std::nullopt;
  }
  /* The base mesh closed, consistently oriented and outward (its limit surface is then too). */
  if (grids_closed_ < 0) {
    const Object &object_orig = *DEG_get_original(&object);
    const Mesh &base = *id_cast<const Mesh *>(object_orig.data);
    const OffsetIndices<int> faces = base.faces();
    const Span<int2> edges = base.edges();
    const Span<int> corner_edges = base.corner_edges();
    const Span<int> corner_verts = base.corner_verts();
    const Span<float3> base_positions = base.vert_positions();
    bool closed = !edges.is_empty();
    Array<int> edge_faces(edges.size(), 0);
    Array<int> edge_sides(edges.size(), 0);
    for (const int face : faces.index_range()) {
      for (const int corner : faces[face]) {
        const int edge = corner_edges[corner];
        edge_faces[edge]++;
        edge_sides[edge] += edges[edge][0] == corner_verts[corner] ? 1 : -1;
      }
    }
    for (const int64_t e : edges.index_range()) {
      if ((edge_faces[e] != 0 && edge_faces[e] != 2) || edge_sides[e] != 0) {
        closed = false;
        break;
      }
    }
    double volume = 0.0;
    for (const int face : faces.index_range()) {
      const Span<int> verts = corner_verts.slice(faces[face]);
      for (int i = 1; i + 1 < verts.size(); i++) {
        volume += double(math::dot(base_positions[verts[0]],
                                   math::cross(base_positions[verts[i]],
                                               base_positions[verts[i + 1]])));
      }
    }
    grids_closed_ = (closed && volume > 0.0) ? 1 : 0;
  }
  if (grids_closed_ == 0) {
    return std::nullopt;
  }
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int64_t grids_num = subdiv_ccg.positions.size() / key.grid_area;
  const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
  if (grid_cones_.size() != grids_num) {
    /* Not culled until made (below, a little at a time). */
    grid_cones_ = Array<NodeCone>(grids_num);
    grid_cones_dirty_.clear_and_shrink();
    grid_cones_dirty_grids_ = BitVector<>(grids_num, true);
  }
  for (const int64_t i : grid_cones_dirty_.index_range()) {
    if (grid_cones_dirty_[i] && i < nodes.size()) {
      for (const int grid : nodes[i].grids()) {
        grid_cones_dirty_grids_[grid].set();
      }
    }
  }
  grid_cones_dirty_.clear_and_shrink();
  /* Moved grids' cones again only once the surface has been still for a moment (not during a
   * stroke, nor between quick strokes), at most ~1.5 ms in each 8 ms, a grid at a time: until
   * then those grids are drawn. */
  const double now = BLI_time_now_seconds();
  if (!cull.painting && now - grid_cones_last_tag_ > 0.25) {
    if (now - grid_cones_window_start_ > 0.008) {
      grid_cones_window_start_ = now;
      grid_cones_window_used_ = 0.0;
    }
    for (const int64_t grid : grid_cones_dirty_grids_.index_range()) {
      if (grid_cones_window_used_ > 0.0015) {
        break;
      }
      if (!grid_cones_dirty_grids_[grid]) {
        continue;
      }
      const double start = BLI_time_now_seconds();
      this->calc_grid_cones(object, IndexRange(grid, 1));
      grid_cones_dirty_grids_[grid].reset();
      grid_cones_window_used_ += BLI_time_now_seconds() - start;
    }
  }
  const BitSpan dirty_grids = grid_cones_dirty_grids_;

  const Span<int> materials = this->ensure_material_indices(object);
  const int64_t call = ++grid_cull_calls_;
  Vector<MergedBatch> result;
  visible_nodes.foreach_index([&](const int i) {
    gpu::Batch *batch = node_batches[i];
    if (batch == nullptr) {
      return;
    }
    const int material = materials.is_empty() ? 0 : materials[i];
    const Span<int> grids = nodes[i].grids();
    const uint index_len = batch->elem ? batch->elem->index_len_get() : 0;
    if (grids.is_empty() || index_len == 0 || index_len % grids.size() != 0) {
      result.append({batch, material, i});
      return;
    }
    /* Without hidden faces every grid has the same number of triangles, one after another. */
    const uint per_grid = index_len / uint(grids.size());
    Vector<bool, 16> drawn(grids.size());
    bool all = true, none = true;
    for (const int k : grids.index_range()) {
      drawn[k] = dirty_grids[grids[k]] || !cone_all_back(grid_cones_[grids[k]], cull);
      all &= drawn[k];
      none &= !drawn[k];
    }
    if (all) {
      result.append({batch, material, i});
      return;
    }
    if (none) {
      return;
    }
    for (int k = 0; k < grids.size();) {
      if (!drawn[k]) {
        k++;
        continue;
      }
      int end = k;
      while (end < grids.size() && drawn[end]) {
        end++;
      }
      const uint start = uint(k) * per_grid, len = uint(end - k) * per_grid;
      const std::pair<uintptr_t, uint64_t> key_range(uintptr_t(batch),
                                                     (uint64_t(start) << 32) | len);
      GridRangeBatch &entry = grid_range_batches_.lookup_or_add_cb(key_range, [&]() {
        GridRangeBatch new_entry;
        new_entry.ibo = gpu::IndexBufPtr(GPU_indexbuf_create_subrange(batch->elem, start, len));
        new_entry.batch = GPU_batch_create(GPU_PRIM_TRIS, nullptr, new_entry.ibo.get());
        for (gpu::VertBuf *vbo : batch->verts) {
          if (vbo) {
            GPU_batch_vertbuf_add(new_entry.batch, vbo, false);
          }
        }
        return new_entry;
      });
      entry.last_use = call;
      result.append({entry.batch, material, i});
      k = end;
    }
  });
  if (grid_range_batches_.size() > 256) {
    grid_range_batches_.remove_if([&](const auto &item) {
      if (item.value.last_use + 32 < call) {
        GPU_batch_discard(item.value.batch);
        return true;
      }
      return false;
    });
  }
  return result;
#else
  UNUSED_VARS(object, node_batches, visible_nodes, cull);
  return std::nullopt;
#endif
}

bool DrawCacheImpl::ensure_dense_lod(const Object &object, const OrigMeshData &orig_mesh_data)
{
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const int64_t nodes_num = pbvh.nodes_num();
  if (direct_mesh_tris_lod_ &&
      direct_mesh_tri_offsets_lod_.size() == DenseLod::levels_num * nodes_num + 1)
  {
    return true;
  }
  PRF_scope(ProfileCategory::Draw);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
  const VArraySpan hide_poly = *orig_mesh_data.attributes.lookup<bool>(".hide_poly",
                                                                       bke::AttrDomain::Face);
  Array<Span<int>> node_faces(nodes_num);
  for (const int64_t i : IndexRange(nodes_num)) {
    node_faces[i] = nodes[i].faces();
  }
  DenseLod lod;
  sharit_dense_lod_build(bke::pbvh::vert_positions_eval_from_eval(object),
                         mesh.faces(),
                         mesh.corner_tris(),
                         mesh.corner_verts(),
                         hide_poly,
                         node_faces,
                         lod);
  const int64_t verts_num = mesh.verts_num;
  if (lod.indices.is_empty() || lod.indices.size() > INT_MAX || verts_num == 0) {
    return false;
  }
  GPUIndexBufBuilder builder;
  GPU_indexbuf_init(&builder, GPU_PRIM_TRIS, uint(lod.indices.size() / 3), INT_MAX);
  GPU_indexbuf_get_data(&builder).copy_from(lod.indices);
  direct_mesh_tris_lod_ = gpu::IndexBufPtr(
      GPU_indexbuf_build_ex(&builder, 0, uint(verts_num - 1), false));
  direct_mesh_tri_offsets_lod_ = std::move(lod.offsets);
  direct_node_mean_edge_ = std::move(lod.mean_edge);
  dense_lod_level_ = {};
  return true;
}

std::optional<Vector<DrawCache::MergedBatch>> DrawCacheImpl::ensure_merged_tris_batches(
    const Object &object,
    const ViewportRequest &request,
    const IndexMask &visible_nodes,
    const std::optional<BackfaceCull> &cull,
    const Span<float> node_units_per_pixel)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  if (pbvh.type() != bke::pbvh::Type::Mesh || SHARIT_DEV_SWITCH("merge_draws_off_")) {
    return std::nullopt;
  }
  const Object &object_orig = *DEG_get_original(&object);
  const OrigMeshData orig_mesh_data{*id_cast<const Mesh *>(object_orig.data)};
  this->ensure_use_flat_layout(object, orig_mesh_data);
  this->free_nodes_with_changed_topology(pbvh);
  /* Face sets per triangle (a storage buffer the overlay reads); the vertices get white. */
  const bool wants_face_sets = std::any_of(
      request.attributes.begin(), request.attributes.end(), [](const AttributeRequest &attr) {
        const CustomRequest *custom = std::get_if<CustomRequest>(&attr);
        return custom && *custom == CustomRequest::FaceSet;
      });
  /* A face-domain color for Workbench (the requests taking derivative normals): per triangle, not
   * in the vertex buffers (see #MergedBatch::face_colors). */
  Vector<AttributeRequest, 8> vertex_attributes;
  std::optional<std::string> face_color_name;
  /* Corner-domain attributes for Workbench (UVs, corner colors): drawn by corner, with the
   * positions and normals pulled in the vertex shader (see #direct_corner_tris_). */
  Vector<std::string, 2> corner_names;
  const bool corner_attrs = request.flat_from_derivatives &&
                            !SHARIT_DEV_SWITCH("direct_corner_attrs_off_");
  for (const AttributeRequest &attr : request.attributes) {
    if (const GenericRequest *name = std::get_if<GenericRequest>(&attr)) {
      const bke::GAttributeReader reader = orig_mesh_data.attributes.lookup(*name);
      if (corner_attrs && reader && reader.domain == bke::AttrDomain::Corner) {
        corner_names.append(*name);
        continue;
      }
      if (request.flat_from_derivatives && reader && reader.domain == bke::AttrDomain::Face &&
          (reader.varray.type().is<ColorGeometry4f>() ||
           reader.varray.type().is<ColorGeometry4b>()))
      {
        if (face_color_name) {
          return std::nullopt;
        }
        face_color_name = *name;
        continue;
      }
    }
    vertex_attributes.append(attr);
  }
  const Vector<gpu::VertBuf *> vbos = this->ensure_direct_vbos(
      object, orig_mesh_data, vertex_attributes, request.flat_from_derivatives, true);
  if (vbos.is_empty()) {
    return std::nullopt;
  }
  const bool pulled = !corner_names.is_empty();
  if (pulled) {
    /* The pulled draws take exactly a position and a normal per vertex. */
    if (face_color_name || vertex_attributes.size() != 2) {
      return std::nullopt;
    }
    int customs = 0;
    for (const AttributeRequest &attr : vertex_attributes) {
      const CustomRequest *custom = std::get_if<CustomRequest>(&attr);
      if (custom && *custom == CustomRequest::Position) {
        customs |= 1;
      }
      else if (custom && *custom == CustomRequest::Normal) {
        customs |= 2;
      }
    }
    if (customs != 3) {
      return std::nullopt;
    }
  }
  /* Flat and smooth faces apart (#direct_mesh_parts_): made again when that changed. */
  {
    Span<bool> sharp_faces;
    const MeshShading shading = mesh_shading(orig_mesh_data.attributes, &sharp_faces);
    const int parts = shading == MeshShading::Mixed ? 2 : 1;
    const void *sharp_key = parts == 2 ? sharp_faces.data() : nullptr;
    if (direct_mesh_tris_ && (parts != direct_mesh_parts_ || sharp_key != direct_mesh_sharp_key_))
    {
      this->free_direct_mesh_tris();
    }
  }
  if (!direct_mesh_tris_) {
    this->ensure_direct_tri_indices(object, orig_mesh_data, visible_nodes, false);
  }
  const int parts = direct_mesh_parts_;
  if (!direct_mesh_tris_ || direct_mesh_tri_offsets_.size() != parts * pbvh.nodes_num() + 1) {
    return std::nullopt;
  }
  Vector<gpu::VertBuf *, 2> corner_vbos;
  if (pulled) {
    const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
    const Span<int> corner_verts = mesh.corner_verts();
    if (!this->ensure_direct_corner_tris(object, orig_mesh_data) ||
        !this->ensure_direct_array(direct_corner_verts_,
                                   corner_vert_format(),
                                   corner_verts.data(),
                                   corner_verts.size()))
    {
      return std::nullopt;
    }
    for (const std::string &name : corner_names) {
      gpu::VertBuf *vbo = this->ensure_direct_generic(
          object, orig_mesh_data, name, corner_verts.size(), bke::AttrDomain::Corner);
      if (vbo == nullptr) {
        return std::nullopt;
      }
      corner_vbos.append(vbo);
    }
  }
  /* SHARiT (F6): the sculpt renderer draws wires on a mesh with triangles or n-gons. */
  gpu::StorageBuf *wire_edge_tris = sharit_sculpt_wire_edges_wanted() ?
                                        this->ensure_direct_wire_edge_tris(object,
                                                                           orig_mesh_data) :
                                        nullptr;
  gpu::StorageBuf *face_set_tris = nullptr;
  if (wants_face_sets && orig_mesh_data.attributes.contains(".sculpt_face_set")) {
    face_set_tris = this->ensure_direct_face_set_tris(object, orig_mesh_data);
    if (face_set_tris == nullptr) {
      return std::nullopt;
    }
  }
  gpu::StorageBuf *face_colors = nullptr;
  if (face_color_name) {
    face_colors = this->ensure_direct_face_color_tris(object, orig_mesh_data, *face_color_name);
    if (face_colors == nullptr) {
      return std::nullopt;
    }
  }
  /* Shaded mixed meshes: the flat part's face normals per triangle (exact; else the engine would
   * take them from derivatives, a few 1/255 off). */
  gpu::VertBuf *face_normals = nullptr;
  int64_t flat_start_tri = 0;
  if (parts == 2 && request.flat_from_derivatives &&
      std::any_of(vertex_attributes.begin(),
                  vertex_attributes.end(),
                  [](const AttributeRequest &attr) {
                    const CustomRequest *custom = std::get_if<CustomRequest>(&attr);
                    return custom && *custom == CustomRequest::Normal;
                  }) &&
      !SHARIT_DEV_SWITCH("face_normal_tris_off_"))
  {
    face_normals = this->ensure_direct_face_normal_tris(object, orig_mesh_data);
    if (face_normals == nullptr) {
      return std::nullopt;
    }
    flat_start_tri = direct_mesh_tri_offsets_[pbvh.nodes_num()] / 3;
  }
  const Span<int> materials = this->ensure_material_indices(object);
  const Span<int64_t> offsets = direct_mesh_tri_offsets_;
  const int64_t call = ++direct_merged_calls_;

  /* Back-face culling: nodes whose triangles all face away from the eye are left out. */
  IndexMaskMemory cull_memory;
  IndexMask draw_nodes = visible_nodes;
  if (cull && direct_mesh_closed_ && !SHARIT_DEV_SWITCH("backface_cull_off_")) {
    const int64_t nodes_num = pbvh.nodes_num();
    if (direct_cones_.size() != nodes_num) {
      direct_cones_ = Array<NodeCone>(nodes_num);
      direct_cones_dirty_.clear_and_shrink();
      this->calc_direct_cones(object, IndexRange(nodes_num));
    }
    else if (!cull->painting && !direct_cones_dirty_.is_empty()) {
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT: the draw right after an undo or redo (or any other change outside a stroke)
       * leaves the changed nodes' cones (2-3 ms at 5.24M faces, memory bound) to the next draw,
       * which it asks for: those nodes are drawn unculled meanwhile, which changes no pixel. At
       * most one draw in a row skips them. Off switch `cones_defer_off_`. */
      const uint64_t draw = sharit_viewport_draw_count();
      if ((!direct_cones_deferred_ || draw == direct_cones_deferred_draw_) &&
          !SHARIT_DEV_SWITCH("cones_defer_off_"))
      {
        if (!direct_cones_deferred_) {
          direct_cones_deferred_draw_ = draw;
          if (SHARIT_DEV_SWITCH("undo_time_log_")) {
            bke::pbvh::sculpt_debug_log("cones deferred");
          }
        }
        direct_cones_deferred_ = true;
        DRW_viewport_request_redraw();
      }
      else
#endif
      {
        const IndexMask dirty = IndexMask::from_bits(
            IndexRange(std::min<int64_t>(direct_cones_dirty_.size(), nodes_num)),
            direct_cones_dirty_,
            cull_memory);
#ifdef WITH_APPLE_CROSSPLATFORM
        const bool time_log = SHARIT_DEV_SWITCH("undo_time_log_");
        const double t0 = time_log ? BLI_time_now_seconds() : 0.0;
#endif
        this->calc_direct_cones(object, dirty);
#ifdef WITH_APPLE_CROSSPLATFORM
        if (time_log) {
          char line[96];
          SNPRINTF(line,
                   "cones made: %lld nodes %.3f ms%s",
                   (long long)dirty.size(),
                   (BLI_time_now_seconds() - t0) * 1e3,
                   direct_cones_deferred_ ? " (deferred draw)" : "");
          bke::pbvh::sculpt_debug_log(line);
        }
#endif
        direct_cones_dirty_.clear_and_shrink();
        direct_cones_deferred_ = false;
      }
    }
    const BitSpan dirty_bits = direct_cones_dirty_;
    draw_nodes = IndexMask::from_predicate(visible_nodes, cull_memory, [&](const int i) {
      if (i < dirty_bits.size() && dirty_bits[i]) {
        return true;
      }
      return !cone_all_back(direct_cones_[i], *cull);
    });
  }
  Map<uint64_t, MergedEntry> &entries = direct_merged_.lookup_or_add_default(request);

  /* SHARiT (F4): while the view moves, nodes whose edges are far below a pixel take the coarse
   * level (meshes without per-triangle data: face sets, face colors, mixed shading, corners).
   * Off with `dense_lod_off_`, and while the sculpt renderer draws the wireframe in its pass
   * (`sharit_sculpt_lod_block_set` in `draw_sculpt.cc` leaves `node_units_per_pixel` empty). */
  const bool lod = !node_units_per_pixel.is_empty() && !pulled && face_set_tris == nullptr &&
                   face_colors == nullptr && parts == 1 &&
                   !SHARIT_DEV_SWITCH("dense_lod_off_") &&
                   this->ensure_dense_lod(object, orig_mesh_data);
  if (lod && dense_lod_level_.size() < pbvh.nodes_num()) {
    Array<uint8_t> levels(pbvh.nodes_num(), 0);
    levels.as_mutable_span().take_front(dense_lod_level_.size()).copy_from(dense_lod_level_);
    dense_lod_level_ = std::move(levels);
  }
  /* The coarsest level whose edges stay under about a pixel: level l (cells 2^l edges) below
   * 0.6 / 2^(l-1) pixels per edge. A node goes finer again only above 0.7 / 2^(l-1) (as
   * multires). */
  /* SHARiT (F6/orbit, measurement): `dense_lod_wide_` / `dense_lod_wider_` take the coarse level
   * at twice / three times the edge length (a coarser picture while the view moves; the settle
   * frame is full detail as always). Off by default. */
  const float lod_scale = !lod                                      ? 1.0f :
                          SHARIT_DEV_SWITCH("dense_lod_wider_") ? 3.0f :
                          SHARIT_DEV_SWITCH("dense_lod_wide_")  ? 2.0f :
                                                                   1.0f;
  const auto level_for = [](const float pixels, const float limit) {
    int level = 0;
    float bound = limit;
    while (level < DenseLod::levels_num && pixels < bound) {
      level++;
      bound *= 0.5f;
    }
    return level;
  };
  const auto node_level = [&](const int i) -> int {
    if (!lod || i >= node_units_per_pixel.size() || node_units_per_pixel[i] <= 0.0f) {
      return 0;
    }
    const float pixels = direct_node_mean_edge_[i] / node_units_per_pixel[i];
    int level = level_for(pixels, 0.6f * lod_scale);
    const int last = dense_lod_level_[i];
    if (last > level && level_for(pixels, 0.7f * lod_scale) >= last) {
      level = last;
    }
    dense_lod_level_[i] = uint8_t(level);
    return level;
  };
  const bool log_counts = lod && SHARIT_DEV_SWITCH("dense_lod_log_") &&
                          (dense_lod_log_calls_++ % 120) == 0;
  std::array<int64_t, DenseLod::levels_num + 1> log_nodes{}, log_tris{};

  Vector<MergedBatch> result;
  int64_t run_start = 0, run_end = 0;
  int run_material = 0, run_node = 0;
  bool flat_part = false;
  int run_level = 0;
  const auto flush = [&]() {
    if (run_end <= run_start) {
      return;
    }
    /* The top bit: by corner (the switch may change what a request gets). */
    const uint64_t key = (uint64_t(run_start) << 32) | uint64_t(run_end - run_start) |
                         (pulled ? (uint64_t(1) << 63) : 0) |
                         (uint64_t(run_level) << 60);
    MergedEntry &entry = entries.lookup_or_add_cb(key, [&]() {
      MergedEntry new_entry;
      new_entry.ibo = gpu::IndexBufPtr(GPU_indexbuf_create_subrange(
          run_level > 0 ? direct_mesh_tris_lod_.get() :
          pulled     ? direct_corner_tris_.get() :
                       direct_mesh_tris_.get(),
          uint(run_start),
          uint(run_end - run_start)));
      new_entry.batch = GPU_batch_create(GPU_PRIM_TRIS, nullptr, new_entry.ibo.get());
      if (pulled) {
        for (gpu::VertBuf *vbo : corner_vbos) {
          GPU_batch_vertbuf_add(new_entry.batch, vbo, false);
        }
      }
      else {
        for (gpu::VertBuf *vbo : vbos) {
          GPU_batch_vertbuf_add(new_entry.batch, vbo, false);
        }
      }
      return new_entry;
    });
    entry.last_use = call;
    result.append({});
    MergedBatch &batch = result.last();
    batch.batch = entry.batch;
    batch.material_index = run_material;
    batch.first_node = run_node;
    batch.face_set_tri_colors = face_set_tris;
    /* Coarse runs aren't the faces' triangles: never with the mask (the sculpt renderer also
     * keeps the coarse level off while it draws wires). */
    batch.wire_edge_tris = run_level > 0 ? nullptr : wire_edge_tris;
    BLI_assert(run_level == 0 || wire_edge_tris == nullptr);
    /* Coarse runs have no per-triangle data (see `lod`). */
    batch.first_tri = run_level > 0 ? 0 : int(run_start / 3);
    batch.flat_normals = flat_part;
    batch.face_colors = face_colors;
    if (flat_part && face_normals) {
      batch.face_normals = face_normals;
      batch.first_normal_tri = int(run_start / 3 - flat_start_tri);
    }
    if (pulled) {
      batch.pull_corner_verts = direct_corner_verts_.vbo.get();
      batch.pull_positions = direct_positions_.vbo.get();
      batch.pull_normals = direct_normals_.vbo.get();
    }
    run_start = run_end = 0;
  };
  /* Visible nodes in index order: neighbors in the buffer (nodes without triangles in between
   * don't break a run) with the same material become one draw. Each part apart. */
  const int64_t nodes_num = pbvh.nodes_num();
  for (const int part : IndexRange(parts)) {
    flat_part = part == 1;
    draw_nodes.foreach_index([&](const int i) {
      const int level = node_level(i);
      const Span<int64_t> node_offsets = level > 0 ? direct_mesh_tri_offsets_lod_.as_span() :
                                                     offsets;
      const int64_t slot = level > 0 ? (level - 1) * nodes_num + i : part * nodes_num + i;
      const int64_t start = node_offsets[slot];
      const int64_t end = node_offsets[slot + 1];
      if (log_counts) {
        log_nodes[level]++;
        log_tris[level] += (end - start) / 3;
      }
      if (start == end) {
        return;
      }
      const int material = materials.is_empty() ? 0 : materials[i];
      if (run_end > run_start && start == run_end && material == run_material &&
          level == run_level)
      {
        run_end = end;
        return;
      }
      flush();
      run_start = start;
      run_end = end;
      run_material = material;
      run_node = i;
      run_level = level;
    });
    flush();
  }
  if (log_counts) {
    char line[256];
    SNPRINTF(line,
             "lod draws %d  nodes/tris full %lld/%lld  L1 %lld/%lld  L2 %lld/%lld  L3 %lld/%lld\n",
             int(result.size()),
             (long long)log_nodes[0],
             (long long)log_tris[0],
             (long long)log_nodes[1],
             (long long)log_tris[1],
             (long long)log_nodes[2],
             (long long)log_tris[2],
             (long long)log_nodes[3],
             (long long)log_tris[3]);
    sharit_dense_lod_log(line);
  }
  /* Runs not drawn for a while (the view moved): freed. Batches handed out in this redraw are
   * recent, so they stay. */
  if (entries.size() > 512) {
    entries.remove_if([&](const auto &item) {
      if (item.value.last_use + 32 < call) {
        GPU_batch_discard(item.value.batch);
        return true;
      }
      return false;
    });
  }
  return result;
#else
  UNUSED_VARS(object, request, visible_nodes, cull, node_units_per_pixel);
  return std::nullopt;
#endif
}

Span<gpu::IndexBufPtr> DrawCacheImpl::ensure_direct_lines_indices(
    const Object &object,
    const OrigMeshData &orig_mesh_data,
    const IndexMask &node_mask,
    const bool coarse)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const bool grids = pbvh.type() == bke::pbvh::Type::Grids;
  Vector<gpu::IndexBufPtr> &ibos = (coarse && grids) ? direct_lines_ibos_coarse_ :
                                                       direct_lines_ibos_;
  ibos.resize(pbvh.nodes_num());
  IndexMaskMemory memory;
  const IndexMask nodes_to_calculate = IndexMask::from_predicate(
      node_mask, memory, [&](const int i) { return !ibos[i]; });
  if (nodes_to_calculate.is_empty()) {
    return ibos;
  }
  if (grids) {
    const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
    const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
    const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
    nodes_to_calculate.foreach_index(
        [&](const int i) {
          ibos[i] = create_lines_index_grids(
              key, subdiv_ccg.grid_hidden, coarse, nodes[i].grids(), false, true);
        },
        exec_mode::grain_size(1));
  }
  else {
    const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
    const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
    const OffsetIndices<int> faces = mesh.faces();
    const Span<int> corner_verts = mesh.corner_verts();
    const VArraySpan hide_poly = *orig_mesh_data.attributes.lookup<bool>(".hide_poly",
                                                                         bke::AttrDomain::Face);
    nodes_to_calculate.foreach_index(
        [&](const int i) {
          ibos[i] = create_lines_index_mesh_direct(
              faces, corner_verts, hide_poly, nodes[i].faces());
        },
        exec_mode::grain_size(1));
  }
  return ibos;
}

BitSpan DrawCacheImpl::ensure_use_flat_layout(const Object &object,
                                              const OrigMeshData &orig_mesh_data)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  if (use_flat_layout_.size() != pbvh.nodes_num()) {
    use_flat_layout_ = calc_use_flat_layout(object, orig_mesh_data);
  }
  return use_flat_layout_;
}

/**
 * Multires: uploads again the rows of a node's grids its moved tiles cover (#AttributeData::
 * moved_tiles), positions or normals, into the node's vertex buffer as it was last filled.
 * `pad` widens the rows by that many tiles each way (a normal depends on its neighbors).
 * Returns false if the buffer doesn't have the layout expected (then extract it whole).
 */
static bool upload_grids_moved_rows(const Object &object,
                                    const OrigMeshData &orig_mesh_data,
                                    const bool flat_layout,
                                    const bool normals_attr,
                                    const bke::pbvh::GridsNode &node,
                                    const BitVector<> &moved_tiles,
                                    gpu::VertBuf &vbo)
{
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<int> grids = node.grids();
  const int grid_size = key.grid_size;
  const int quads = grid_size - 1;
  const int tiles = bke::pbvh::grid_tiles(grid_size);
  const int64_t tiles_per_grid = int64_t(tiles) * tiles;
  if (moved_tiles.size() != grids.size() * tiles_per_grid) {
    return false;
  }
  const int64_t verts_per_grid = flat_layout ? int64_t(quads) * quads * 4 : key.grid_area;
  if (GPU_vertbuf_get_vertex_len(&vbo) != grids.size() * verts_per_grid) {
    return false;
  }
  const int64_t stride = GPU_vertbuf_get_format(&vbo)->stride;
  if (stride != (normals_attr ? int64_t(sizeof(short4)) : int64_t(sizeof(float3)))) {
    return false;
  }
  VArraySpan<bool> sharp_faces;
  if (normals_attr && flat_layout) {
    sharp_faces = *orig_mesh_data.attributes.lookup<bool>("sharp_face", bke::AttrDomain::Face);
  }
  /* Flat shading: a quad's normal is made from its own corners, so it changes only in the tiles
   * that moved (a moved vertex marks every tile it's a corner in), and isn't shared across grids. */
  const bool all_flat = normals_attr && flat_layout && !sharp_faces.is_empty() &&
                        std::all_of(grids.begin(), grids.end(), [&](const int grid) {
                          return sharp_faces[subdiv_ccg.grid_to_face_map[grid]];
                        });
  if (normals_attr && !all_flat) {
    /* A normal on a grid's edge is shared with the neighboring grid: a move in an edge tile can
     * change normals there, so the node's normals go whole. */
    for (const int64_t t : moved_tiles.index_range()) {
      if (!moved_tiles[t]) {
        continue;
      }
      const int tile = int(t % tiles_per_grid);
      const int tx = tile % tiles, ty = tile / tiles;
      if (tx == 0 || ty == 0 || tx == tiles - 1 || ty == tiles - 1) {
        return false;
      }
    }
  }
  const Span<float3> positions = subdiv_ccg.positions;
  const Span<float3> normals = subdiv_ccg.normals;
  /* Smooth normals change one vertex beyond a moved one: a tile row more each side. */
  const int pad = (normals_attr && !all_flat) ? 1 : 0;

  Vector<float3> position_rows;
  Vector<short4> normal_rows;
  for (const int i : grids.index_range()) {
    int row_min = tiles, row_max = -1;
    for (const int64_t t : IndexRange(tiles_per_grid)) {
      if (moved_tiles[i * tiles_per_grid + t]) {
        row_min = std::min(row_min, int(t / tiles));
        row_max = std::max(row_max, int(t / tiles));
      }
    }
    if (row_max < 0) {
      continue;
    }
    row_min = std::max(row_min - pad, 0);
    row_max = std::min(row_max + pad, tiles - 1);
    const int grid = grids[i];
    const Span<float3> grid_positions = positions.slice(bke::ccg::grid_range(key, grid));
    const Span<float3> grid_normals = normals.slice(bke::ccg::grid_range(key, grid));
    /* Vertex rows (indexed layout) or quad rows (flat layout) of the tile rows. */
    const int y0 = row_min * bke::pbvh::GRID_TILE;
    const int y_end = flat_layout ? std::min((row_max + 1) * bke::pbvh::GRID_TILE, quads) :
                                    std::min((row_max + 1) * bke::pbvh::GRID_TILE + 1, grid_size);
    const int64_t first = i * verts_per_grid +
                          (flat_layout ? int64_t(y0) * quads * 4 : int64_t(y0) * grid_size);
    const int64_t count = flat_layout ? int64_t(y_end - y0) * quads * 4 :
                                        int64_t(y_end - y0) * grid_size;
    if (!normals_attr) {
      if (!flat_layout) {
        GPU_vertbuf_update_sub(&vbo,
                               uint(first * stride),
                               uint(count * stride),
                               grid_positions.slice(y0 * grid_size, count).data());
        continue;
      }
      position_rows.resize(count);
      float3 *data = position_rows.data();
      for (int y = y0; y < y_end; y++) {
        for (int x = 0; x < quads; x++) {
          *data++ = grid_positions[CCG_grid_xy_to_index(grid_size, x, y)];
          *data++ = grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y)];
          *data++ = grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y + 1)];
          *data++ = grid_positions[CCG_grid_xy_to_index(grid_size, x, y + 1)];
        }
      }
      GPU_vertbuf_update_sub(
          &vbo, uint(first * stride), uint(count * stride), position_rows.data());
      continue;
    }
    normal_rows.resize(count);
    short4 *data = normal_rows.data();
    if (!flat_layout) {
      for (const float3 &normal : grid_normals.slice(y0 * grid_size, count)) {
        *data++ = normal_float_to_short(normal);
      }
    }
    else if (!sharp_faces.is_empty() && sharp_faces[subdiv_ccg.grid_to_face_map[grid]]) {
      for (int y = y0; y < y_end; y++) {
        for (int x = 0; x < quads; x++) {
          float3 no;
          normal_quad_v3(no,
                         grid_positions[CCG_grid_xy_to_index(grid_size, x, y + 1)],
                         grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y + 1)],
                         grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y)],
                         grid_positions[CCG_grid_xy_to_index(grid_size, x, y)]);
          std::fill_n(data, 4, normal_float_to_short(no));
          data += 4;
        }
      }
    }
    else {
      for (int y = y0; y < y_end; y++) {
        for (int x = 0; x < quads; x++) {
          std::fill_n(
              data, 4, normal_float_to_short(grid_normals[CCG_grid_xy_to_index(grid_size, x, y)]));
          data += 4;
        }
      }
    }
    GPU_vertbuf_update_sub(&vbo, uint(first * stride), uint(count * stride), normal_rows.data());
  }
  return true;
}

/**
 * Development self-check (#bke::pbvh::sculpt_debug_verify): the node's whole buffer read back from
 * the GPU after a partial upload, against the values a full extraction would give.
 */
static void verify_grids_upload(const Object &object,
                                const OrigMeshData &orig_mesh_data,
                                const bool flat_layout,
                                const bool normals_attr,
                                const bke::pbvh::GridsNode &node,
                                const gpu::VertBuf &vbo)
{
  const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const int grid_size = key.grid_size, quads = grid_size - 1;
  const Span<int> grids = node.grids();
  const int64_t len = GPU_vertbuf_get_vertex_len(&vbo);
  const int64_t stride = GPU_vertbuf_get_format(&vbo)->stride;
  Array<uint8_t> gpu_bytes(len * stride);
  GPU_vertbuf_read(&vbo, gpu_bytes.data());
  /* Expected values, as #fill_positions_grids / #fill_normals_grids make them. */
  Vector<float3> expect_pos;
  Vector<short4> expect_nor;
  const VArraySpan sharp_faces = *orig_mesh_data.attributes.lookup<bool>("sharp_face",
                                                                         bke::AttrDomain::Face);
  for (const int grid : grids) {
    const Span<float3> p = subdiv_ccg.positions.as_span().slice(bke::ccg::grid_range(key, grid));
    const Span<float3> n = subdiv_ccg.normals.as_span().slice(bke::ccg::grid_range(key, grid));
    const bool sharp = !sharp_faces.is_empty() && sharp_faces[subdiv_ccg.grid_to_face_map[grid]];
    if (!flat_layout) {
      for (const int64_t v : p.index_range()) {
        if (normals_attr) {
          expect_nor.append(normal_float_to_short(n[v]));
        }
        else {
          expect_pos.append(p[v]);
        }
      }
      continue;
    }
    for (int y = 0; y < quads; y++) {
      for (int x = 0; x < quads; x++) {
        if (!normals_attr) {
          expect_pos.append(p[CCG_grid_xy_to_index(grid_size, x, y)]);
          expect_pos.append(p[CCG_grid_xy_to_index(grid_size, x + 1, y)]);
          expect_pos.append(p[CCG_grid_xy_to_index(grid_size, x + 1, y + 1)]);
          expect_pos.append(p[CCG_grid_xy_to_index(grid_size, x, y + 1)]);
          continue;
        }
        float3 no = n[CCG_grid_xy_to_index(grid_size, x, y)];
        if (sharp) {
          normal_quad_v3(no,
                         p[CCG_grid_xy_to_index(grid_size, x, y + 1)],
                         p[CCG_grid_xy_to_index(grid_size, x + 1, y + 1)],
                         p[CCG_grid_xy_to_index(grid_size, x + 1, y)],
                         p[CCG_grid_xy_to_index(grid_size, x, y)]);
        }
        expect_nor.append_n_times(normal_float_to_short(no), 4);
      }
    }
  }
  int64_t differ = 0;
  int64_t first_differ = -1;
  const int64_t expected_len = normals_attr ? expect_nor.size() : expect_pos.size();
  if (expected_len == len) {
    const uint8_t *expected_bytes = normals_attr ? reinterpret_cast<const uint8_t *>(expect_nor.data()) :
                                                   reinterpret_cast<const uint8_t *>(expect_pos.data());
    for (int64_t v = 0; v < len; v++) {
      if (memcmp(gpu_bytes.data() + v * stride, expected_bytes + v * stride, stride)) {
        differ++;
        if (first_differ < 0) {
          first_differ = v;
        }
      }
    }
  }
  if (first_differ >= 0) {
    /* Where it is: grid, quad (flat) or vertex (indexed), and the values. */
    const int64_t per_grid = flat_layout ? int64_t(quads) * quads * 4 : key.grid_area;
    const int64_t grid_i = first_differ / per_grid, local = first_differ % per_grid;
    char where[200];
    if (flat_layout) {
      const int64_t quad = local / 4;
      SNPRINTF(where,
               "  first at grid %lld quad x %lld y %lld corner %lld",
               (long long)grid_i,
               (long long)(quad % quads),
               (long long)(quad / quads),
               (long long)(local % 4));
    }
    else {
      SNPRINTF(where,
               "  first at grid %lld vertex x %lld y %lld",
               (long long)grid_i,
               (long long)(local % grid_size),
               (long long)(local / grid_size));
    }
    bke::pbvh::sculpt_debug_log(where);
    if (!normals_attr) {
      const float3 gpu_value = *reinterpret_cast<const float3 *>(gpu_bytes.data() +
                                                                first_differ * stride);
      const float3 cpu_value = expect_pos[first_differ];
      char values[200];
      SNPRINTF(values,
               "  gpu %.7g %.7g %.7g cpu %.7g %.7g %.7g (grid size %d)",
               gpu_value.x,
               gpu_value.y,
               gpu_value.z,
               cpu_value.x,
               cpu_value.y,
               cpu_value.z,
               grid_size);
      bke::pbvh::sculpt_debug_log(values);
    }
  }
  char line[200];
  SNPRINTF(line,
           "upload %s node: %lld verts, layout %s, differ %lld%s",
           normals_attr ? "normals" : "positions",
           (long long)len,
           flat_layout ? "flat" : "indexed",
           (long long)differ,
           expected_len == len ? "" : " (length mismatch)");
  bke::pbvh::sculpt_debug_log(line);
}

BLI_NOINLINE static void flush_vbo_data(const Span<gpu::VertBufPtr> vbos,
                                        const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Draw);
  node_mask.foreach_index([&](const int i) { GPU_vertbuf_use(vbos[i].get()); });
}

Span<gpu::VertBufPtr> DrawCacheImpl::ensure_attribute_data(const Object &object,
                                                           const OrigMeshData &orig_mesh_data,
                                                           const AttributeRequest &attr,
                                                           const IndexMask &node_mask)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  AttributeData &data = attribute_vbos_.lookup_or_add_default(attr);
  Vector<gpu::VertBufPtr> &vbos = data.vbos;
  vbos.resize(pbvh.nodes_num());

  /* The nodes we recompute here are a combination of:
   *   1. null VBOs, which correspond to nodes that either haven't been drawn before, or have been
   *      cleared completely by #free_nodes_with_changed_topology.
   *   2. Nodes that have been tagged dirty as their values are changed.
   * We also only process a subset of the nodes referenced by the caller, for example to only
   * recompute visible nodes. */
  IndexMaskMemory memory;
  const IndexMask empty_mask = IndexMask::from_predicate(
      node_mask, memory, [&](const int i) { return !vbos[i]; });
  const IndexMask dirty_mask = IndexMask::from_bits(
      node_mask.slice_content(data.dirty_nodes.index_range()), data.dirty_nodes, memory);
  const IndexMask mask = IndexMask::from_union(empty_mask, dirty_mask, memory);

  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh: {
      if (const CustomRequest *request_type = std::get_if<CustomRequest>(&attr)) {
        switch (*request_type) {
          case CustomRequest::Position:
            update_positions_mesh(object, mask, vbos);
            break;
          case CustomRequest::Normal:
            update_normals_mesh(object, mask, vbos);
            break;
          case CustomRequest::Mask:
            update_masks_mesh(object, orig_mesh_data, mask, vbos);
            break;
          case CustomRequest::FaceSet:
            update_face_sets_mesh(object, orig_mesh_data, mask, vbos);
            break;
        }
      }
      else {
        update_generic_attribute_mesh(
            object, orig_mesh_data, mask, std::get<GenericRequest>(attr), vbos);
      }
      break;
    }
    case bke::pbvh::Type::Grids: {
      if (const CustomRequest *request_type = std::get_if<CustomRequest>(&attr)) {
        /* Nodes a brush moved in some tiles only: those rows alone (the rest whole). */
        IndexMask whole_mask = mask;
        if (ELEM(*request_type, CustomRequest::Position, CustomRequest::Normal) &&
            !data.moved_tiles.is_empty())
        {
          const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();
          const bool normals_attr = *request_type == CustomRequest::Normal;
          /* Flat shading from derivatives (iPad): Workbench doesn't read these normals, so while
           * a stroke moves a node they wait; the node stays dirty, and the first redraw without new
           * moves (the stroke paused or ended) uploads them whole, for the other engines. */
          const bool skip_normals = normals_attr && pbvh_grids_flat_from_derivatives(object);
          Vector<int> partial;
          mask.foreach_index([&](const int i) {
            if (!vbos[i] || i >= data.dirty_nodes.size() || !data.dirty_nodes[i]) {
              return;
            }
            const BitVector<> *tiles = data.moved_tiles.lookup_ptr(i);
            if (skip_normals && tiles) {
              partial.append(i);
              data.deferred_nodes.append(i);
              return;
            }
            if (tiles && upload_grids_moved_rows(object,
                                                 orig_mesh_data,
                                                 use_flat_layout_[i],
                                                 normals_attr,
                                                 nodes[i],
                                                 *tiles,
                                                 *vbos[i]))
            {
              partial.append(i);
              if (bke::pbvh::sculpt_debug_verify()) {
                verify_grids_upload(
                    object, orig_mesh_data, use_flat_layout_[i], normals_attr, nodes[i], *vbos[i]);
              }
            }
          });
          if (!partial.is_empty()) {
            const IndexMask partial_mask = IndexMask::from_indices(partial.as_span(), memory);
            whole_mask = IndexMask::from_difference(mask, partial_mask, memory);
          }
        }
        mask.foreach_index([&](const int i) { data.moved_tiles.remove(i); });
        switch (*request_type) {
          case CustomRequest::Position:
            fill_positions_grids(object, use_flat_layout_, whole_mask, vbos);
            break;
          case CustomRequest::Normal:
            fill_normals_grids(object, orig_mesh_data, use_flat_layout_, whole_mask, vbos);
            break;
          case CustomRequest::Mask:
            fill_masks_grids(object, use_flat_layout_, mask, vbos);
            break;
          case CustomRequest::FaceSet:
            fill_face_sets_grids(object, orig_mesh_data, use_flat_layout_, mask, vbos);
            break;
        }
      }
      else {
        update_generic_attribute_grids(
            object, orig_mesh_data, use_flat_layout_, mask, std::get<GenericRequest>(attr), vbos);
      }
      break;
    }
    case bke::pbvh::Type::BMesh: {
      if (const CustomRequest *request_type = std::get_if<CustomRequest>(&attr)) {
        switch (*request_type) {
          case CustomRequest::Position:
            update_positions_bmesh(object, mask, vbos);
            break;
          case CustomRequest::Normal:
            update_normals_bmesh(object, mask, vbos);
            break;
          case CustomRequest::Mask:
            update_masks_bmesh(object, mask, vbos);
            break;
          case CustomRequest::FaceSet:
            update_face_sets_bmesh(object, orig_mesh_data, mask, vbos);
            break;
        }
      }
      else {
        update_generic_attribute_bmesh(
            object, orig_mesh_data, mask, std::get<GenericRequest>(attr), vbos);
      }
      break;
    }
  }

  /* TODO: It would be good to deallocate the bit vector if all of the bits have been reset to
   * avoid unnecessary processing in subsequent redraws. */
  dirty_mask.foreach_index_optimized<int>([&](const int i) { data.dirty_nodes[i].reset(); });
  /* Left dirty on purpose (see `skip_normals`). */
  for (const int i : data.deferred_nodes) {
    data.dirty_nodes[i].set();
  }
  data.deferred_nodes.clear();

  flush_vbo_data(vbos, mask);

  return vbos;
}

Span<gpu::IndexBufPtr> DrawCacheImpl::ensure_tri_indices(const Object &object,
                                                         const OrigMeshData &orig_mesh_data,
                                                         const IndexMask &node_mask,
                                                         const bool coarse)
{
  PRF_scope(ProfileCategory::Draw);
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  switch (pbvh.type()) {
    case bke::pbvh::Type::Mesh: {
      const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();

      Vector<gpu::IndexBufPtr> &ibos = tris_ibos_;
      ibos.resize(nodes.size());

      /* Whenever a node's visible triangle count has changed the index buffers are freed, so we
       * only recalculate null IBOs here. A new mask is recalculated for more even task
       * distribution between threads. */
      IndexMaskMemory memory;
      const IndexMask nodes_to_calculate = IndexMask::from_predicate(
          node_mask, memory, [&](const int i) { return !ibos[i]; });

      const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(object);
      const OffsetIndices<int> faces = mesh.faces();
      const Span<int3> corner_tris = mesh.corner_tris();
      const bke::AttributeAccessor attributes = orig_mesh_data.attributes;
      const VArraySpan hide_poly = *attributes.lookup<bool>(".hide_poly", bke::AttrDomain::Face);
      nodes_to_calculate.foreach_index(
          [&](const int i) {
            ibos[i] = create_tri_index_mesh(faces, corner_tris, hide_poly, nodes[i]);
          },
          exec_mode::grain_size(1));
      return ibos;
    }
    case bke::pbvh::Type::Grids: {
      /* Unlike the other geometry types, multires grids use indexed vertex buffers because when
       * there are no flat faces, vertices can be shared between neighboring quads. This results in
       * a 4x decrease in the amount of data uploaded. Theoretically it also means freeing VBOs
       * because of visibility changes is unnecessary.
       *
       * TODO: With the "flat layout" and no hidden faces, the index buffers are unnecessary, we
       * should avoid creating them in that case. */
      const Span<bke::pbvh::GridsNode> nodes = pbvh.nodes<bke::pbvh::GridsNode>();

      Vector<gpu::IndexBufPtr> &ibos = coarse ? tris_ibos_coarse_ : tris_ibos_;
      ibos.resize(nodes.size());

      /* Whenever a node's visible triangle count has changed the index buffers are freed, so we
       * only recalculate null IBOs here. A new mask is recalculated for more even task
       * distribution between threads. */
      IndexMaskMemory memory;
      const IndexMask nodes_to_calculate = IndexMask::from_predicate(
          node_mask, memory, [&](const int i) { return !ibos[i]; });

      const SubdivCCG &subdiv_ccg = *object.runtime->sculpt_session->subdiv_ccg;
      const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);

      nodes_to_calculate.foreach_index(
          [&](const int i) {
            ibos[i] = create_tri_index_grids(
                key, subdiv_ccg.grid_hidden, coarse, nodes[i].grids(), use_flat_layout_[i]);
          },
          exec_mode::grain_size(1));
      return ibos;
    }
    case bke::pbvh::Type::BMesh:
      return {};
  }
  BLI_assert_unreachable();
  return {};
}

Span<gpu::Batch *> DrawCacheImpl::ensure_tris_batches(const Object &object,
                                                      const ViewportRequest &request,
                                                      const IndexMask &nodes_to_update)
{
  bke::sculpt_timing::Scope upload_timing(bke::sculpt_timing::DrawUpload);
  PRF_scope(ProfileCategory::Draw);
  const Object &object_orig = *DEG_get_original(&object);
  const OrigMeshData orig_mesh_data{*id_cast<const Mesh *>(object_orig.data)};
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);

  this->ensure_use_flat_layout(object, orig_mesh_data);
  this->free_nodes_with_changed_topology(pbvh);

  /* Direct drawing: the arrays themselves, nothing to extract or upload. */
  const Vector<gpu::VertBuf *> direct_vbos = this->ensure_direct_vbos(
      object, orig_mesh_data, request.attributes, request.flat_from_derivatives);
  if (!direct_vbos.is_empty()) {
    const Span<gpu::IndexBufPtr> direct_ibos = this->ensure_direct_tri_indices(
        object, orig_mesh_data, nodes_to_update, request.use_coarse_grids);
    Vector<gpu::Batch *> &batches = direct_tris_batches_.lookup_or_add_default(request);
    batches.resize(pbvh.nodes_num(), nullptr);
    nodes_to_update.foreach_index(
        [&](const int i) {
          if (!batches[i]) {
            batches[i] = GPU_batch_create(GPU_PRIM_TRIS, nullptr, direct_ibos[i].get());
            for (gpu::VertBuf *vbo : direct_vbos) {
              GPU_batch_vertbuf_add(batches[i], vbo, false);
            }
          }
        },
        exec_mode::grain_size(64));
    return batches;
  }

  const Span<gpu::IndexBufPtr> ibos = this->ensure_tri_indices(
      object, orig_mesh_data, nodes_to_update, request.use_coarse_grids);

  for (const AttributeRequest &attr : request.attributes) {
    this->ensure_attribute_data(object, orig_mesh_data, attr, nodes_to_update);
  }

  /* Collect VBO spans in a different loop because #ensure_attribute_data invalidates the allocated
   * arrays when its map is changed. */
  Vector<Span<gpu::VertBufPtr>> attr_vbos;
  for (const AttributeRequest &attr : request.attributes) {
    if (const AttributeData *attr_data = attribute_vbos_.lookup_ptr(attr)) {
      attr_vbos.append(attr_data->vbos);
    }
  }

  /* Except for the first iteration of the draw loop, we only need to rebuild batches for nodes
   * with changed topology (visible triangle count). */
  Vector<gpu::Batch *> &batches = tris_batches_.lookup_or_add_default(request);
  batches.resize(pbvh.nodes_num(), nullptr);
  nodes_to_update.foreach_index(
      [&](const int i) {
        if (!batches[i]) {
          batches[i] = GPU_batch_create(
              GPU_PRIM_TRIS, nullptr, ibos.is_empty() ? nullptr : ibos[i].get());
          for (const Span<gpu::VertBufPtr> vbos : attr_vbos) {
            GPU_batch_vertbuf_add(batches[i], vbos[i].get(), false);
          }
        }
      },
      exec_mode::grain_size(64));

  return batches;
}

Vector<gpu::Batch *> DrawCacheImpl::ensure_tris_batches_lod(const Object &object,
                                                            const ViewportRequest &request,
                                                            const IndexMask &nodes_to_update,
                                                            const IndexMask &visible_nodes,
                                                            const Span<float> node_quad_pixels)
{
  PRF_scope(ProfileCategory::Draw);
  /* The full-detail batches; this also brings the vertex data up to date, once. */
  Vector<gpu::Batch *> result(this->ensure_tris_batches(object, request, nodes_to_update));
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  if (pbvh.type() != bke::pbvh::Type::Grids || request.use_coarse_grids) {
    return result;
  }

  /* Coarse below 0.6 pixels per quad edge (1.2 once coarse), full detail again above 0.7. The gap
   * keeps a node near the limit from switching back and forth while a stroke reshapes it, and
   * gives every caller in a redraw the same choice, so overlays match the surface. */
  constexpr float coarse_below_px = 0.6f;
  constexpr float fine_above_px = 0.7f;
  lod_coarse_.resize(std::max<int64_t>(lod_coarse_.size(), pbvh.nodes_num()), false);
  Vector<int> coarse_indices;
  visible_nodes.foreach_index([&](const int i) {
    const float pixels = node_quad_pixels[i];
    const bool coarse = lod_coarse_[i] ? pixels <= fine_above_px : pixels < coarse_below_px;
    lod_coarse_[i].set(coarse);
    if (coarse) {
      coarse_indices.append(i);
    }
  });
  if (coarse_indices.is_empty()) {
    return result;
  }
  IndexMaskMemory memory;
  const IndexMask coarse_nodes = IndexMask::from_indices(coarse_indices.as_span(), memory);

  const Object &object_orig = *DEG_get_original(&object);
  const OrigMeshData orig_mesh_data{*id_cast<const Mesh *>(object_orig.data)};

  /* Direct drawing: the same arrays, the coarse indices. */
  const Vector<gpu::VertBuf *> direct_vbos = this->ensure_direct_vbos(
      object, orig_mesh_data, request.attributes, request.flat_from_derivatives);
  if (!direct_vbos.is_empty()) {
    const Span<gpu::IndexBufPtr> direct_ibos = this->ensure_direct_tri_indices(
        object, orig_mesh_data, coarse_nodes, true);
    Vector<gpu::Batch *> &batches = direct_tris_batches_.lookup_or_add_default(
        ViewportRequest{request.attributes, true, request.flat_from_derivatives});
    batches.resize(pbvh.nodes_num(), nullptr);
    coarse_nodes.foreach_index([&](const int i) {
      if (!batches[i]) {
        batches[i] = GPU_batch_create(GPU_PRIM_TRIS, nullptr, direct_ibos[i].get());
        for (gpu::VertBuf *vbo : direct_vbos) {
          GPU_batch_vertbuf_add(batches[i], vbo, false);
        }
      }
      result[i] = batches[i];
    });
    return result;
  }

  const Span<gpu::IndexBufPtr> ibos = this->ensure_tri_indices(
      object, orig_mesh_data, coarse_nodes, true);

  /* The same vertex buffers as the full-detail batches (no second attribute update: that would
   * upload the nodes #ensure_attribute_data deferred on purpose). */
  Vector<Span<gpu::VertBufPtr>> attr_vbos;
  for (const AttributeRequest &attr : request.attributes) {
    if (const AttributeData *attr_data = attribute_vbos_.lookup_ptr(attr)) {
      attr_vbos.append(attr_data->vbos);
    }
  }

  Vector<gpu::Batch *> &batches = tris_batches_.lookup_or_add_default(
      ViewportRequest{request.attributes, true, request.flat_from_derivatives});
  batches.resize(pbvh.nodes_num(), nullptr);
  coarse_nodes.foreach_index([&](const int i) {
    if (!batches[i]) {
      batches[i] = GPU_batch_create(GPU_PRIM_TRIS, nullptr, ibos[i].get());
      for (const Span<gpu::VertBufPtr> vbos : attr_vbos) {
        GPU_batch_vertbuf_add(batches[i], vbos[i].get(), false);
      }
    }
    result[i] = batches[i];
  });
  return result;
}

Span<gpu::Batch *> DrawCacheImpl::ensure_lines_batches(const Object &object,
                                                       const ViewportRequest &request,
                                                       const IndexMask &nodes_to_update)
{
  bke::sculpt_timing::Scope upload_timing(bke::sculpt_timing::DrawUpload);
  PRF_scope(ProfileCategory::Draw);
  const Object &object_orig = *DEG_get_original(&object);
  const OrigMeshData orig_mesh_data(*id_cast<const Mesh *>(object_orig.data));
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);

  this->ensure_use_flat_layout(object, orig_mesh_data);
  this->free_nodes_with_changed_topology(pbvh);

  /* Direct drawing: the position array itself. */
  const AttributeRequest position_request = CustomRequest::Position;
  const Vector<gpu::VertBuf *> direct_vbos = this->ensure_direct_vbos(
      object, orig_mesh_data, Span<AttributeRequest>(&position_request, 1), true, false, true);
  if (!direct_vbos.is_empty()) {
    const Span<gpu::IndexBufPtr> direct_ibos = this->ensure_direct_lines_indices(
        object, orig_mesh_data, nodes_to_update, request.use_coarse_grids);
    Vector<gpu::Batch *> &batches = (request.use_coarse_grids &&
                                     pbvh.type() == bke::pbvh::Type::Grids) ?
                                        direct_lines_batches_coarse_ :
                                        direct_lines_batches_;
    batches.resize(pbvh.nodes_num(), nullptr);
    nodes_to_update.foreach_index(
        [&](const int i) {
          if (!batches[i]) {
            batches[i] = GPU_batch_create(GPU_PRIM_LINES, nullptr, direct_ibos[i].get());
            GPU_batch_vertbuf_add(batches[i], direct_vbos.first(), false);
          }
        },
        exec_mode::grain_size(64));
    return batches;
  }

  const Span<gpu::VertBufPtr> position = this->ensure_attribute_data(
      object, orig_mesh_data, CustomRequest::Position, nodes_to_update);
  const Span<gpu::IndexBufPtr> lines = this->ensure_lines_indices(
      object, orig_mesh_data, nodes_to_update, request.use_coarse_grids);

  /* Except for the first iteration of the draw loop, we only need to rebuild batches for nodes
   * with changed topology (visible triangle count). */
  Vector<gpu::Batch *> &batches = request.use_coarse_grids ? lines_batches_coarse_ :
                                                             lines_batches_;
  batches.resize(pbvh.nodes_num(), nullptr);
  nodes_to_update.foreach_index(
      [&](const int i) {
        if (!batches[i]) {
          batches[i] = GPU_batch_create(GPU_PRIM_LINES, nullptr, lines[i].get());
          GPU_batch_vertbuf_add(batches[i], position[i].get(), false);
        }
      },
      exec_mode::grain_size(64));

  return batches;
}

Span<int> DrawCacheImpl::ensure_material_indices(const Object &object)
{
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Object &object_orig = *DEG_get_original(&object);
  const OrigMeshData orig_mesh_data(*id_cast<const Mesh *>(object_orig.data));
  if (orig_mesh_data.attributes.contains("material_index") &&
      material_indices_.size() != pbvh.nodes_num())
  {
    material_indices_ = calc_material_indices(object, orig_mesh_data);
  }
  return material_indices_;
}

}  // namespace draw::pbvh
}  // namespace blender

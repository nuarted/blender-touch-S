/* SPDX-FileCopyrightText: 2023 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup bke
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include <algorithm>
#include <cfloat>
#include <atomic>
#include <dirent.h>
#include <thread>
#include <cstdio>
#include <string>
#include <mutex>
#include <optional>
#include <utility>

#include "BLI_array_utils.hh"
#include "BLI_bit_span_ops.hh"
#include "BLI_bounds.hh"
#include "BLI_map.hh"
#include "BLI_time.hh"
#include "BLI_string.hh"
#include "BLI_path_utils.hh"
#include "BLI_fileops_types.hh"
#include "BLI_fileops.hh"
#include "BKE_appdir.hh"
#include "BLI_math_geom_c.hh"
#include "BLI_math_matrix_c.hh"
#include "BLI_math_vector.hh"
#include "BLI_math_vector_c.hh"
#include "BLI_stack.hh"
#include "BLI_task.hh"
#include "BLI_utildefines.hh"
#include "BLI_vector.hh"
#include "BLI_vector_set.hh"

#include "DNA_object_types.h"

#include "BKE_attribute.hh"
#include "BKE_ccg.hh"
#include "BKE_mesh.hh"
#include "BKE_object.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_sharit_damage.hh"
#include "BKE_sharit_preset_bounds.hh"
#include "BKE_sculpt_timing.hh"
#include "BKE_paint_bvh_pixels.hh"
#include "BKE_subdiv_ccg.hh"

#include "DEG_depsgraph_query.hh"

#include "PRF_profile.hh"

#include "bmesh.hh"

#include "pbvh_intern.hh"

#include "BLI_sharit_dev_switch.hh"

namespace blender {

namespace bke::pbvh {

#define STACK_FIXED_DEPTH 100

/** Create invalid bounds for use with #math::min_max. */
static Bounds<float3> negative_bounds()
{
  return {float3(std::numeric_limits<float>::max()), float3(std::numeric_limits<float>::lowest())};
}

static Bounds<float3> merge_bounds(const Bounds<float3> &a, const Bounds<float3> &b)
{
  return bounds::merge(a, b);
}

int partition_along_axis(const Span<float3> face_centers,
                         MutableSpan<int> faces,
                         const int axis,
                         const float middle)
{
  const int *split = std::partition(faces.begin(), faces.end(), [&](const int face) {
    return face_centers[face][axis] >= middle;
  });
  return split - faces.begin();
}

int partition_material_indices(const Span<int> material_indices, MutableSpan<int> faces)
{
  const int first = material_indices[faces.first()];
  const int *split = std::partition(
      faces.begin(), faces.end(), [&](const int face) { return material_indices[face] == first; });
  return split - faces.begin();
}

BLI_NOINLINE static void build_mesh_leaf_nodes(const int verts_num,
                                               const OffsetIndices<int> faces,
                                               const Span<int> corner_verts,
                                               MutableSpan<MeshNode> nodes)
{
  PRF_scope(ProfileCategory::Core);
  Array<Array<int>> verts_per_node(nodes.size(), NoInitialization());
  threading::parallel_for(nodes.index_range(), 8, [&](const IndexRange range) {
    Set<int> verts;
    for (const int i : range) {
      MeshNode &node = nodes[i];

      verts.clear();
      int corners_count = 0;
      for (const int face_index : node.face_indices_) {
        const IndexRange face = faces[face_index];
        verts.add_multiple(corner_verts.slice(face));
        corners_count += face.size();
      }
      nodes[i].corners_num_ = corners_count;

      new (&verts_per_node[i]) Array<int>(verts.size());
      std::copy(verts.begin(), verts.end(), verts_per_node[i].begin());
      std::ranges::sort(verts_per_node[i]);
    }
  });

  Vector<int> owned_verts;
  Vector<int> shared_verts;
  BitVector<> vert_used(verts_num);
  for (const int i : nodes.index_range()) {
    MeshNode &node = nodes[i];

    owned_verts.clear();
    shared_verts.clear();
    for (const int vert : verts_per_node[i]) {
      if (vert_used[vert]) {
        shared_verts.append(vert);
      }
      else {
        vert_used[vert].set();
        owned_verts.append(vert);
      }
    }
    node.unique_verts_num_ = owned_verts.size();
    node.vert_indices_.reserve(owned_verts.size() + shared_verts.size());
    node.vert_indices_.add_multiple(owned_verts);
    node.vert_indices_.add_multiple(shared_verts);
  }
}

bool leaf_needs_material_split(const Span<int> faces, const Span<int> material_indices)
{
  if (material_indices.is_empty()) {
    return false;
  }
  const int first = material_indices[faces.first()];
  return std::any_of(
      faces.begin(), faces.end(), [&](const int face) { return material_indices[face] != first; });
}

static void build_nodes_recursive_mesh(const Span<int> material_indices,
                                       const int leaf_limit,
                                       const int node_index,
                                       const int parent_index,
                                       const std::optional<Bounds<float3>> &bounds_precalc,
                                       const Span<float3> face_centers,
                                       const int depth,
                                       MutableSpan<int> faces,
                                       Vector<MeshNode> &nodes)
{
  PRF_scope(ProfileCategory::Core);
  BLI_assert(parent_index >= -1);

  MeshNode &node = nodes[node_index];
  node.parent_ = parent_index;

  /* Decide whether this is a leaf or not */
  const bool below_leaf_limit = faces.size() <= leaf_limit || depth >= STACK_FIXED_DEPTH - 1;
  if (below_leaf_limit) {
    if (!leaf_needs_material_split(faces, material_indices)) {
      node.flag_ |= Node::Leaf;
      node.face_indices_ = faces;
      return;
    }
  }

  /* Add two child nodes */
  nodes[node_index].children_offset_ = nodes.size();
  nodes.resize(nodes.size() + 2);

  int split;
  if (!below_leaf_limit) {
    Bounds<float3> bounds;
    if (bounds_precalc) {
      bounds = *bounds_precalc;
    }
    else {
      bounds = threading::parallel_reduce(
          faces.index_range(),
          1024,
          negative_bounds(),
          [&](const IndexRange range, Bounds<float3> value) {
            for (const int face : faces.slice(range)) {
              math::min_max(face_centers[face], value.min, value.max);
            }
            return value;
          },
          merge_bounds);
    }
    const int axis = math::dominant_axis(bounds.max - bounds.min);

    /* Partition primitives along that axis */
    split = partition_along_axis(
        face_centers, faces, axis, math::midpoint(bounds.min[axis], bounds.max[axis]));
  }
  else {
    /* Partition primitives by material */
    split = partition_material_indices(material_indices, faces);
  }

  /* Build children */
  build_nodes_recursive_mesh(material_indices,
                             leaf_limit,
                             nodes[node_index].children_offset_,
                             node_index,
                             std::nullopt,
                             face_centers,
                             depth + 1,
                             faces.take_front(split),
                             nodes);
  build_nodes_recursive_mesh(material_indices,
                             leaf_limit,
                             nodes[node_index].children_offset_ + 1,
                             node_index,
                             std::nullopt,
                             face_centers,
                             depth + 1,
                             faces.drop_front(split),
                             nodes);
}

Tree Tree::from_spatially_organized_mesh(const Mesh &mesh)
{
  PRF_scope(ProfileCategory::Core);

  Tree pbvh(Type::Mesh);
  const Span<float3> vert_positions = mesh.vert_positions();

  const Span<MeshGroup> &spatial_groups = *mesh.runtime->spatial_groups;

  if (spatial_groups.is_empty()) {
    return pbvh;
  }

  Vector<MeshNode> &nodes = std::get<Vector<MeshNode>>(pbvh.nodes_);
  nodes.resize(spatial_groups.size());

  pbvh.prim_indices_.reinitialize(mesh.faces_num);
  array_utils::fill_index_range<int>(pbvh.prim_indices_);

  threading::parallel_for(nodes.index_range(), 8, [&](const IndexRange range) {
    for (const int node_idx : range) {
      MeshNode &pbvh_node = nodes[node_idx];
      pbvh_node.parent_ = spatial_groups[node_idx].parent;

      if (spatial_groups[node_idx].children_offset != 0) {
        pbvh_node.children_offset_ = spatial_groups[node_idx].children_offset;
      }
      else {
        pbvh_node.children_offset_ = 0;
        pbvh_node.flag_ = Node::Leaf;

        const IndexRange face_range = spatial_groups[node_idx].faces;
        const int face_count = face_range.size();

        if (face_count > 0) {
          pbvh_node.face_indices_ = Span<int>(&pbvh.prim_indices_[face_range.start()], face_count);

          pbvh_node.corners_num_ = spatial_groups[node_idx].corners_count;

          pbvh_node.unique_verts_num_ = spatial_groups[node_idx].unique_verts.size();

          pbvh_node.vert_indices_.reserve(spatial_groups[node_idx].unique_verts.size() +
                                          spatial_groups[node_idx].shared_verts.size());

          for (const int i : spatial_groups[node_idx].unique_verts.index_range()) {
            const int vert_idx = spatial_groups[node_idx].unique_verts.start() + i;
            pbvh_node.vert_indices_.add(vert_idx);
          }

          for (const int vert_idx : spatial_groups[node_idx].shared_verts) {
            pbvh_node.vert_indices_.add(vert_idx);
          }
        }
        else {
          pbvh_node.unique_verts_num_ = 0;
          pbvh_node.corners_num_ = 0;
        }
      }
    }
  });

  pbvh.tag_positions_changed(nodes.index_range());
  pbvh.update_bounds_mesh(vert_positions);
  store_bounds_orig(pbvh);

  const AttributeAccessor attributes = mesh.attributes();
  const VArraySpan hide_vert = *attributes.lookup<bool>(".hide_vert", AttrDomain::Point);

  if (!hide_vert.is_empty()) {
    threading::parallel_for(nodes.index_range(), 8, [&](const IndexRange range) {
      for (const int i : range) {
        node_update_visibility_mesh(hide_vert, nodes[i]);
      }
    });
  }

  update_mask_mesh(mesh, nodes.index_range(), pbvh);

  return pbvh;
}

Tree Tree::from_mesh(const Mesh &mesh)
{
  PRF_scope(ProfileCategory::Core);
  if (mesh.runtime->spatial_groups) {
    return from_spatially_organized_mesh(mesh);
  }
  Tree pbvh(Type::Mesh);
  const Span<float3> vert_positions = mesh.vert_positions();
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  if (faces.is_empty()) {
    return pbvh;
  }

  constexpr int leaf_limit = MESH_LEAF_LIMIT;
  static_assert(leaf_limit < std::numeric_limits<MeshNode::LocalVertMapIndexT>::max());

  Array<float3> face_centers(faces.size());
  const Bounds<float3> bounds = threading::parallel_reduce(
      faces.index_range(),
      1024,
      negative_bounds(),
      [&](const IndexRange range, const Bounds<float3> &init) {
        Bounds<float3> current = init;
        for (const int face : range) {
          const Bounds<float3> bounds = calc_face_bounds(vert_positions,
                                                         corner_verts.slice(faces[face]));
          face_centers[face] = bounds.center();
          current = bounds::merge(current, bounds);
        }
        return current;
      },
      merge_bounds);

  const AttributeAccessor attributes = mesh.attributes();
  const VArraySpan hide_vert = *attributes.lookup<bool>(".hide_vert", AttrDomain::Point);
  const VArraySpan material_index = *attributes.lookup<int>("material_index", AttrDomain::Face);

  pbvh.prim_indices_.reinitialize(faces.size());
  array_utils::fill_index_range<int>(pbvh.prim_indices_);

  Vector<MeshNode> &nodes = std::get<Vector<MeshNode>>(pbvh.nodes_);
  nodes.resize(1);
  {
    build_nodes_recursive_mesh(
        material_index, leaf_limit, 0, -1, bounds, face_centers, 0, pbvh.prim_indices_, nodes);
  }

  build_mesh_leaf_nodes(mesh.verts_num, faces, corner_verts, nodes);

  pbvh.tag_positions_changed(nodes.index_range());

  pbvh.update_bounds_mesh(vert_positions);
  store_bounds_orig(pbvh);

  if (!hide_vert.is_empty()) {
    threading::parallel_for(nodes.index_range(), 8, [&](const IndexRange range) {
      for (const int i : range) {
        node_update_visibility_mesh(hide_vert, nodes[i]);
      }
    });
  }

  update_mask_mesh(mesh, nodes.index_range(), pbvh);

  return pbvh;
}

static void build_nodes_recursive_grids(const Span<int> material_indices,
                                        const int leaf_limit,
                                        const int node_index,
                                        const int parent_index,
                                        const std::optional<Bounds<float3>> &bounds_precalc,
                                        const Span<float3> face_centers,
                                        const int depth,
                                        MutableSpan<int> faces,
                                        Vector<GridsNode> &nodes)
{
  PRF_scope(ProfileCategory::Core);
  BLI_assert(parent_index >= -1);

  GridsNode &node = nodes[node_index];
  node.parent_ = parent_index;

  /* Decide whether this is a leaf or not */
  const bool below_leaf_limit = faces.size() <= leaf_limit || depth >= STACK_FIXED_DEPTH - 1;
  if (below_leaf_limit) {
    if (!leaf_needs_material_split(faces, material_indices)) {
      node.flag_ |= Node::Leaf;
      node.prim_indices_ = faces;
      return;
    }
  }

  /* Add two child nodes */
  nodes[node_index].children_offset_ = nodes.size();
  nodes.resize(nodes.size() + 2);

  int split;
  if (!below_leaf_limit) {
    Bounds<float3> bounds;
    if (bounds_precalc) {
      bounds = *bounds_precalc;
    }
    else {
      bounds = threading::parallel_reduce(
          faces.index_range(),
          1024,
          negative_bounds(),
          [&](const IndexRange range, Bounds<float3> value) {
            for (const int face : faces.slice(range)) {
              math::min_max(face_centers[face], value.min, value.max);
            }
            return value;
          },
          merge_bounds);
    }
    const int axis = math::dominant_axis(bounds.max - bounds.min);

    /* Partition primitives along that axis */
    split = partition_along_axis(
        face_centers, faces, axis, math::midpoint(bounds.min[axis], bounds.max[axis]));
  }
  else {
    /* Partition primitives by material */
    split = partition_material_indices(material_indices, faces);
  }

  /* Build children */
  build_nodes_recursive_grids(material_indices,
                              leaf_limit,
                              nodes[node_index].children_offset_,
                              node_index,
                              std::nullopt,
                              face_centers,
                              depth + 1,
                              faces.take_front(split),
                              nodes);
  build_nodes_recursive_grids(material_indices,
                              leaf_limit,
                              nodes[node_index].children_offset_ + 1,
                              node_index,
                              std::nullopt,
                              face_centers,
                              depth + 1,
                              faces.drop_front(split),
                              nodes);
}

static Bounds<float3> calc_face_grid_bounds(const OffsetIndices<int> faces,
                                            const Span<float3> positions,
                                            const CCGKey &key,
                                            const int face)
{
  Bounds<float3> bounds = negative_bounds();
  for (const float3 &position : positions.slice(ccg::face_range(faces, key, face))) {
    math::min_max(position, bounds.min, bounds.max);
  }
  return bounds;
}

Tree Tree::from_grids(const Mesh &base_mesh, const SubdivCCG &subdiv_ccg)
{
  PRF_scope(ProfileCategory::Core);
  Tree pbvh(Type::Grids);
  const OffsetIndices faces = base_mesh.faces();
  if (faces.is_empty()) {
    return pbvh;
  }

  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<float3> positions = subdiv_ccg.positions;
  if (positions.is_empty()) {
    return pbvh;
  }

  /* We use a lower value here compared to regular mesh sculpting because the number of elements is
   * on average 4x as many due to the prim_indices_ being associated with face corners, not faces.
   */
  constexpr int base_limit = 800;
  const int leaf_limit = std::max(base_limit / key.grid_area, 1);

  Array<float3> face_centers(faces.size());
  const Bounds<float3> bounds = threading::parallel_reduce(
      faces.index_range(),
      leaf_limit,
      negative_bounds(),
      [&](const IndexRange range, const Bounds<float3> &init) {
        Bounds<float3> current = init;
        for (const int face : range) {
          const Bounds<float3> bounds = calc_face_grid_bounds(faces, positions, key, face);
          face_centers[face] = bounds.center();
          current = bounds::merge(current, bounds);
        }
        return current;
      },
      merge_bounds);

  const AttributeAccessor attributes = base_mesh.attributes();
  const VArraySpan material_index = *attributes.lookup<int>("material_index", AttrDomain::Face);

  Array<int> face_indices(faces.size());
  array_utils::fill_index_range<int>(face_indices);

  Vector<GridsNode> &nodes = std::get<Vector<GridsNode>>(pbvh.nodes_);
  nodes.resize(1);
  {
    build_nodes_recursive_grids(
        material_index, leaf_limit, 0, -1, bounds, face_centers, 0, face_indices, nodes);
  }

  /* Convert face indices into grid indices. */
  pbvh.prim_indices_.reinitialize(faces.total_size());
  {
    int offset = 0;
    for (const int i : nodes.index_range()) {
      for (const int face : nodes[i].prim_indices_) {
        for (const int corner : faces[face]) {
          pbvh.prim_indices_[offset] = corner;
          offset++;
        }
      }
    }
  }

  /* Change the nodes to reference the BVH prim_indices array instead of the local face indices. */
  Array<int> node_grids_num(nodes.size() + 1);
  threading::parallel_for(nodes.index_range(), 16, [&](const IndexRange range) {
    for (const int i : range) {
      node_grids_num[i] = offset_indices::sum_group_sizes(faces, nodes[i].prim_indices_);
    }
  });
  const OffsetIndices<int> node_grid_offsets = offset_indices::accumulate_counts_to_offsets(
      node_grids_num);

  threading::parallel_for(nodes.index_range(), 512, [&](const IndexRange range) {
    for (const int i : range) {
      nodes[i].prim_indices_ = pbvh.prim_indices_.as_span().slice(node_grid_offsets[i]);
    }
  });

  pbvh.tag_positions_changed(nodes.index_range());

  pbvh.update_bounds_grids(positions, key.grid_area);
  store_bounds_orig(pbvh);

  const BitGroupVector<> &grid_hidden = subdiv_ccg.grid_hidden;
  if (!grid_hidden.is_empty()) {
    threading::parallel_for(nodes.index_range(), 8, [&](const IndexRange range) {
      for (const int i : range) {
        node_update_visibility_grids(grid_hidden, nodes[i]);
      }
    });
  }

  update_mask_grids(subdiv_ccg, nodes.index_range(), pbvh);

  return pbvh;
}

Tree::Tree(const Type type) : type_(type)
{
  switch (type) {
    case bke::pbvh::Type::Mesh:
      nodes_ = Vector<MeshNode>();
      break;
    case bke::pbvh::Type::Grids:
      nodes_ = Vector<GridsNode>();
      break;
    case bke::pbvh::Type::BMesh:
      nodes_ = Vector<BMeshNode>();
      break;
  }
}

int Tree::nodes_num() const
{
  return std::visit([](const auto &nodes) { return nodes.size(); }, this->nodes_);
}

template<> Span<MeshNode> Tree::nodes() const
{
  return std::get<Vector<MeshNode>>(this->nodes_);
}
template<> Span<GridsNode> Tree::nodes() const
{
  return std::get<Vector<GridsNode>>(this->nodes_);
}
template<> Span<BMeshNode> Tree::nodes() const
{
  return std::get<Vector<BMeshNode>>(this->nodes_);
}
template<> MutableSpan<MeshNode> Tree::nodes()
{
  return std::get<Vector<MeshNode>>(this->nodes_);
}
template<> MutableSpan<GridsNode> Tree::nodes()
{
  return std::get<Vector<GridsNode>>(this->nodes_);
}
template<> MutableSpan<BMeshNode> Tree::nodes()
{
  return std::get<Vector<BMeshNode>>(this->nodes_);
}

}  // namespace bke::pbvh

/* Defined in `subdiv_ccg.cc`. */
void subdiv_ccg_update_normals_in_tiles(SubdivCCG &subdiv_ccg,
                                        const IndexMask &full_faces,
                                        const IndexMask &tile_faces,
                                        const Map<int, BitSpan> &grid_tiles);
void subdiv_ccg_verify_grid_normals(const SubdivCCG &subdiv_ccg,
                                    int grid,
                                    int64_t &r_checked,
                                    int64_t &r_differ,
                                    int64_t &r_far,
                                    float &r_worst);

namespace bke::pbvh {

/* Tiles moved by #apply_translations, by node (its #GridsNode::grids span), until the node's next
 * bounds update. */
struct GridMovedTiles {
  int64_t grids_num = 0;
  BitVector<> tiles;
};
static std::mutex g_grid_moves_lock;
static Map<const int *, GridMovedTiles> g_grid_moves;
/** The same moves for drawing (uploads), until the positions are next tagged changed. */
static Map<const int *, GridMovedTiles> g_grid_draw_moves;
/** The same moves for normals, until the positions are next tagged changed. */
static Map<const int *, GridMovedTiles> g_grid_normal_moves;
/**
 * The moves of the stroke since a node's original positions were last put back
 * (#take_grid_stroke_moves); `grids_num` -1 when a node changed without a record.
 */
static Map<const int *, GridMovedTiles> g_grid_stroke_moves;
/**
 * By tree and node, the tiles whose normals are out of date, for nodes whose normals are out of
 * date only in recorded moves. A node with out of date normals and no entry is made whole.
 */
static Map<const Tree *, Map<int, BitVector<>>> g_normal_tiles;

Tree::~Tree()
{
  pixels_free(this);
  std::lock_guard lock(g_grid_moves_lock);
  g_normal_tiles.remove(this);
}


static void merge_moved_tiles(Map<const int *, GridMovedTiles> &moves,
                              const Span<int> grids,
                              const BitVector<> &moved_tiles)
{
  GridMovedTiles &record = moves.lookup_or_add_default(grids.data());
  if (record.grids_num != grids.size() || record.tiles.size() != moved_tiles.size()) {
    record.grids_num = grids.size();
    record.tiles = moved_tiles;
    return;
  }
  for (const int64_t i : moved_tiles.index_range()) {
    if (moved_tiles[i]) {
      record.tiles[i].set();
    }
  }
}

void Tree::tag_positions_changed(const IndexMask &node_mask)
{
  bounds_dirty_.resize(std::max(bounds_dirty_.size(), node_mask.min_array_size()), false);
  normals_dirty_.resize(std::max(normals_dirty_.size(), node_mask.min_array_size()), false);
  node_mask.set_bits(bounds_dirty_);
  if (this->type() == Type::Grids) {
    /* Nodes moved in recorded tiles only get their normals made in those tiles alone. */
    const Span<GridsNode> nodes = this->nodes<GridsNode>();
    std::lock_guard lock(g_grid_moves_lock);
    Map<int, BitVector<>> &tiles = g_normal_tiles.lookup_or_add_default(this);
    const bool debug_log = sculpt_debug_verify();
    std::string debug_text;
    node_mask.foreach_index([&](const int i) {
      const Span<int> grids = nodes[i].grids();
      std::optional<GridMovedTiles> record;
      if (!grids.is_empty()) {
        record = g_grid_normal_moves.pop_try(grids.data());
      }
      const bool usable = record && record->grids_num == grids.size();
      if (debug_log) {
        /* (Development, `sculpt_verify_`: node, already out of date, record usable, its tiles.) */
        int64_t set = 0;
        if (record) {
          for (const int64_t t : record->tiles.index_range()) {
            set += record->tiles[t] ? 1 : 0;
          }
        }
        debug_text += " " + std::to_string(i) + (normals_dirty_[i] ? "d" : "c") +
                      (usable ? "u" : "n") + std::to_string(set);
      }
      if (!usable && !grids.is_empty()) {
        /* A change without a record: what moved in the stroke isn't known any more. */
        g_grid_stroke_moves.add_overwrite(grids.data(), GridMovedTiles{-1, {}});
      }
      if (!normals_dirty_[i]) {
        if (usable) {
          tiles.add_overwrite(i, std::move(record->tiles));
        }
        else {
          tiles.remove(i);
        }
        return;
      }
      BitVector<> *existing = tiles.lookup_ptr(i);
      if (existing && usable && existing->size() == record->tiles.size()) {
        for (const int64_t t : record->tiles.index_range()) {
          if (record->tiles[t]) {
            (*existing)[t].set();
          }
        }
      }
      else {
        tiles.remove(i);
      }
    });
    if (debug_log) {
      sculpt_debug_log(("tag nodes:" + debug_text).substr(0, 400).c_str());
    }
  }
  node_mask.set_bits(normals_dirty_);
  if (this->type() == Type::Grids && sculpt_debug_verify()) {
    std::string text = "tag:";
    node_mask.foreach_index([&](const int i) { text += " " + std::to_string(i); });
    text += " | dirty now:";
    IndexMaskMemory memory;
    IndexMask::from_bits(normals_dirty_, memory).foreach_index(
        [&](const int i) { text += " " + std::to_string(i); });
    sculpt_debug_log(text.substr(0, 400).c_str());
  }
  if (this->draw_data && this->type() == Type::Grids) {
    /* Multires nodes a brush moved in some tiles only: the draw cache uploads those alone. */
    Map<int, BitVector<>> node_tiles;
    {
      const Span<GridsNode> nodes = this->nodes<GridsNode>();
      std::lock_guard lock(g_grid_moves_lock);
      node_mask.foreach_index([&](const int i) {
        const Span<int> grids = nodes[i].grids();
        if (grids.is_empty()) {
          return;
        }
        if (std::optional<GridMovedTiles> record = g_grid_draw_moves.pop_try(grids.data())) {
          if (record->grids_num == grids.size()) {
            node_tiles.add(i, std::move(record->tiles));
          }
        }
      });
    }
    this->draw_data->tag_positions_changed_in_tiles(node_mask, node_tiles);
  }
  else if (this->draw_data) {
    this->draw_data->tag_positions_changed(node_mask);
  }
}

void Tree::tag_visibility_changed(const IndexMask &node_mask)
{
  visibility_dirty_.resize(std::max(visibility_dirty_.size(), node_mask.min_array_size()), false);
  node_mask.set_bits(visibility_dirty_);
  if (this->draw_data) {
    this->draw_data->tag_visibility_changed(node_mask);
  }
}

void Tree::tag_topology_changed(const IndexMask &node_mask)
{
  if (this->draw_data) {
    this->draw_data->tag_topology_changed(node_mask);
  }
}

void Tree::tag_face_sets_changed(const IndexMask &node_mask)
{
  if (this->draw_data) {
    this->draw_data->tag_face_sets_changed(node_mask);
  }
}

void Tree::tag_masks_changed(const IndexMask &node_mask)
{
  if (this->draw_data) {
    this->draw_data->tag_masks_changed(node_mask);
  }
}

void Tree::tag_attribute_changed(const IndexMask &node_mask, const StringRef attribute_name)
{
  if (this->draw_data) {
    this->draw_data->tag_attribute_changed(node_mask, attribute_name);
  }
}

static bool tree_is_empty(const Tree &pbvh)
{
  return std::visit([](const auto &nodes) { return nodes.is_empty(); }, pbvh.nodes_);
}

static Node &first_node(Tree &pbvh)
{
  BLI_assert(!tree_is_empty(pbvh));
  return std::visit([](auto &nodes) -> Node & { return nodes.first(); }, pbvh.nodes_);
}

struct StackItem {
  Node *node;
  bool revisiting;
};

struct PBVHIter {
  Tree *pbvh;
  FunctionRef<bool(Node &)> scb;

  Stack<StackItem, 100> stack;
};

static void pbvh_iter_begin(PBVHIter *iter, Tree &pbvh, FunctionRef<bool(Node &)> scb)
{
  iter->pbvh = &pbvh;
  iter->scb = scb;
  iter->stack.push({&first_node(pbvh), false});
}

static Node *pbvh_iter_next(PBVHIter *iter, Node::Flags leaf_flag)
{
  /* purpose here is to traverse tree, visiting child nodes before their
   * parents, this order is necessary for example computing bounding boxes */

  while (!iter->stack.is_empty()) {
    StackItem item = iter->stack.pop();
    Node *node = item.node;
    bool revisiting = item.revisiting;

    /* on a mesh with no faces this can happen
     * can remove this check if we know meshes have at least 1 face */
    if (node == nullptr) {
      return nullptr;
    }

    /* revisiting node already checked */
    if (revisiting) {
      return node;
    }

    if (iter->scb && !iter->scb(*node)) {
      continue; /* don't traverse, outside of search zone */
    }

    if (node->flag_ & leaf_flag) {
      /* immediately hit leaf node */
      return node;
    }

    /* come back later when children are done */
    iter->stack.push({node, true});

    /* push two child nodes on the stack */
    std::visit(
        [&](auto &nodes) {
          iter->stack.push({&nodes[node->children_offset_ + 1], false});
          iter->stack.push({&nodes[node->children_offset_], false});
        },
        iter->pbvh->nodes_);
  }

  return nullptr;
}

/** \todo Return distance by value from hit_fn. */
static void search_callback_occluded(Tree &pbvh,
                                     const FunctionRef<std::optional<float>(const Node &)> scb,
                                     const FunctionRef<void(Node &node, float *distance)> hit_fn)
{
  if (tree_is_empty(pbvh)) {
    return;
  }

  /* Gather leaf nodes intersecting the ray along with the distance from the ray to the bounds. */
  Vector<std::pair<float, Node *>, 100> hits;
  Stack<Node *, 100> stack;
  stack.push(&first_node(pbvh));
  while (!stack.is_empty()) {
    Node *node = stack.pop();

    const std::optional node_distance = scb(*node);
    if (!node_distance) {
      continue; /* don't traverse, outside of search zone */
    }

    if (node->flag_ & Node::Leaf) {
      hits.append({*node_distance, node});
      continue;
    }

    std::visit(
        [&](auto &nodes) {
          stack.push(&nodes[node->children_offset_ + 1]);
          stack.push(&nodes[node->children_offset_]);
        },
        pbvh.nodes_);
  }

  std::ranges::stable_sort(hits,
                           [](const std::pair<float, Node *> &a,
                              const std::pair<float, Node *> &b) { return a.first < b.first; });

  /* Visit the nodes nearest to farthest. #hit_fn narrows #distance whenever it finds a closer hit,
   * so once a node's bounds start further away than the closest hit so far, neither it nor any
   * later node will contribute. */
  float distance = FLT_MAX;
  for (const auto &[node_distance, node] : hits) {
    if (node_distance >= distance) {
      break;
    }
    hit_fn(*node, &distance);
  }
}

/**
 * Logic used to test whether to use the evaluated mesh for positions.
 * \todo A deeper test of equality of topology array pointers would be better. This is kept for now
 * to avoid changing logic during a refactor.
 */
static bool mesh_topology_count_matches(const Mesh &a, const Mesh &b)
{
  return a.faces_num == b.faces_num && a.corners_num == b.corners_num &&
         a.verts_num == b.verts_num;
}

enum class PositionSource : int8_t {
  Eval,
  EvalDeform,
  Orig,
  RuntimeDeform,
};

struct PositionSourceResult {
  PositionSource cache_source;
  const Mesh *mesh_eval;
};

static PositionSourceResult cache_source_get(const Object &object_orig, const Object &object_eval)
{
  const SculptSession &ss = *object_orig.runtime->sculpt_session;
  const Mesh &mesh_orig = *id_cast<const Mesh *>(object_orig.data);
  BLI_assert(bke::object::pbvh_get(object_orig)->type() == Type::Mesh);
  if (object_orig.mode & (OB_MODE_VERTEX_PAINT | OB_MODE_WEIGHT_PAINT)) {
    if (const Mesh *mesh_eval = BKE_object_get_evaluated_mesh_no_subsurf(&object_eval)) {
      if (mesh_topology_count_matches(*mesh_eval, mesh_orig)) {
        return {PositionSource::Eval, mesh_eval};
      }
    }
    if (!ss.deform_cos.is_empty()) {
      BLI_assert(ss.deform_cos.size() == mesh_orig.verts_num);
      return {PositionSource::RuntimeDeform, nullptr};
    }
    if (const Mesh *mesh_eval = BKE_object_get_mesh_deform_eval(&object_eval)) {
      return {PositionSource::EvalDeform, mesh_eval};
    }
  }

  if (!ss.deform_cos.is_empty()) {
    BLI_assert(ss.deform_cos.size() == mesh_orig.verts_num);
    return {PositionSource::RuntimeDeform, nullptr};
  }

  return {PositionSource::Orig, nullptr};
}

static const SharedCache<Vector<float3>> &vert_normals_cache_eval(const Object &object_orig,
                                                                  const Object &object_eval)
{
  const SculptSession &ss = *object_orig.runtime->sculpt_session;
  const Mesh &mesh_orig = *id_cast<const Mesh *>(object_orig.data);
  BLI_assert(bke::object::pbvh_get(object_orig)->type() == Type::Mesh);

  const PositionSourceResult result = cache_source_get(object_orig, object_eval);
  switch (result.cache_source) {
    case PositionSource::EvalDeform:
      return result.mesh_eval->runtime->vert_normals_true_cache;
    case PositionSource::Eval:
      return result.mesh_eval->runtime->vert_normals_true_cache;
    case PositionSource::RuntimeDeform:
      return ss.vert_normals_deform;
    case PositionSource::Orig:
      return mesh_orig.runtime->vert_normals_true_cache;
  }
  BLI_assert_unreachable();
  return mesh_orig.runtime->vert_normals_true_cache;
}
static SharedCache<Vector<float3>> &vert_normals_cache_eval_for_write(Object &object_orig,
                                                                      Object &object_eval)
{
  return const_cast<SharedCache<Vector<float3>> &>(
      vert_normals_cache_eval(object_orig, object_eval));
}

static const SharedCache<Vector<float3>> &face_normals_cache_eval(const Object &object_orig,
                                                                  const Object &object_eval)
{
  const SculptSession &ss = *object_orig.runtime->sculpt_session;
  const Mesh &mesh_orig = *id_cast<const Mesh *>(object_orig.data);
  BLI_assert(bke::object::pbvh_get(object_orig)->type() == Type::Mesh);
  const PositionSourceResult result = cache_source_get(object_orig, object_eval);
  switch (result.cache_source) {
    case PositionSource::EvalDeform:
      return result.mesh_eval->runtime->face_normals_true_cache;
    case PositionSource::Eval:
      return result.mesh_eval->runtime->face_normals_true_cache;
    case PositionSource::RuntimeDeform:
      return ss.face_normals_deform;
    case PositionSource::Orig:
      return mesh_orig.runtime->face_normals_true_cache;
  }
  BLI_assert_unreachable();
  return mesh_orig.runtime->face_normals_true_cache;
}
static SharedCache<Vector<float3>> &face_normals_cache_eval_for_write(Object &object_orig,
                                                                      Object &object_eval)
{
  return const_cast<SharedCache<Vector<float3>> &>(
      face_normals_cache_eval(object_orig, object_eval));
}

static Span<float3> vert_positions_eval(const Object &object_orig, const Object &object_eval)
{
  const SculptSession &ss = *object_orig.runtime->sculpt_session;
  const Mesh &mesh_orig = *id_cast<const Mesh *>(object_orig.data);
  BLI_assert(bke::object::pbvh_get(object_orig)->type() == Type::Mesh);
  const PositionSourceResult result = cache_source_get(object_orig, object_eval);
  switch (result.cache_source) {
    case PositionSource::EvalDeform:
      return result.mesh_eval->vert_positions();
    case PositionSource::Eval:
      return result.mesh_eval->vert_positions();
    case PositionSource::RuntimeDeform:
      return ss.deform_cos;
    case PositionSource::Orig:
      return mesh_orig.vert_positions();
  }
  BLI_assert_unreachable();
  return mesh_orig.vert_positions();
}

static MutableSpan<float3> vert_positions_eval_for_write(Object &object_orig, Object &object_eval)
{
  SculptSession &ss = *object_orig.runtime->sculpt_session;
  Mesh &mesh_orig = *id_cast<Mesh *>(object_orig.data);
  BLI_assert(bke::object::pbvh_get(object_orig)->type() == Type::Mesh);
  const PositionSourceResult result = cache_source_get(object_orig, object_eval);
  switch (result.cache_source) {
    case PositionSource::EvalDeform:
      return const_cast<Mesh *>(result.mesh_eval)->vert_positions_for_write();
    case PositionSource::Eval:
      return const_cast<Mesh *>(result.mesh_eval)->vert_positions_for_write();
    case PositionSource::RuntimeDeform:
      return ss.deform_cos;
    case PositionSource::Orig:
      return mesh_orig.vert_positions_for_write();
  }
  BLI_assert_unreachable();
  return mesh_orig.vert_positions_for_write();
}

Span<float3> vert_positions_eval(const Depsgraph &depsgraph, const Object &object_orig)
{
  const Object &object_eval = *DEG_get_evaluated(&depsgraph, &const_cast<Object &>(object_orig));
  return vert_positions_eval(object_orig, object_eval);
}

Span<float3> vert_positions_eval_from_eval(const Object &object_eval)
{
  BLI_assert(!DEG_is_original(&object_eval));
  const Object &object_orig = *DEG_get_original(&object_eval);
  return vert_positions_eval(object_orig, object_eval);
}

MutableSpan<float3> vert_positions_eval_for_write(const Depsgraph &depsgraph, Object &object_orig)
{
  Object &object_eval = *DEG_get_evaluated(&depsgraph, &object_orig);
  return vert_positions_eval_for_write(object_orig, object_eval);
}

Span<float3> vert_normals_eval(const Depsgraph &depsgraph, const Object &object_orig)
{
  const Object &object_eval = *DEG_get_evaluated(&depsgraph, &object_orig);
  return vert_normals_cache_eval(object_orig, object_eval).data();
}

Span<float3> vert_normals_eval_from_eval(const Object &object_eval)
{
  BLI_assert(!DEG_is_original(&object_eval));
  const Object &object_orig = *DEG_get_original(&object_eval);
  return vert_normals_cache_eval(object_orig, object_eval).data();
}

Span<float3> face_normals_eval_from_eval(const Object &object_eval)
{
  BLI_assert(!DEG_is_original(&object_eval));
  const Object &object_orig = *DEG_get_original(&object_eval);
  return face_normals_cache_eval(object_orig, object_eval).data();
}

static void normals_calc_faces(const Span<float3> positions,
                               const OffsetIndices<int> faces,
                               const Span<int> corner_verts,
                               const Span<int> face_indices,
                               MutableSpan<float3> face_normals)
{
  PRF_scope(ProfileCategory::Core);
  for (const int i : face_indices) {
    face_normals[i] = mesh::face_normal_calc(positions, corner_verts.slice(faces[i]));
  }
}

static void calc_node_face_normals(const Span<float3> positions,
                                   const OffsetIndices<int> faces,
                                   const Span<int> corner_verts,
                                   const Span<MeshNode> nodes,
                                   const IndexMask &nodes_to_update,
                                   MutableSpan<float3> face_normals)
{
  nodes_to_update.foreach_index(
      [&](const int i) {
        normals_calc_faces(positions, faces, corner_verts, nodes[i].faces(), face_normals);
      },
      exec_mode::grain_size(1));
}

static void normals_calc_verts_simple(const GroupedSpan<int> vert_to_face_map,
                                      const Span<float3> face_normals,
                                      const Span<int> verts,
                                      MutableSpan<float3> vert_normals)
{
  PRF_scope(ProfileCategory::Core);
  for (const int vert : verts) {
    float3 normal(0.0f);
    for (const int face : vert_to_face_map[vert]) {
      normal += face_normals[face];
    }
    float length;
    vert_normals[vert] = math::normalize_and_get_length(normal, length);
    if (length == 0.0f) {
      vert_normals[vert] = float3(0, 0, 1);
    }
  }
}

static void calc_shared_vert_normals(const GroupedSpan<int> vert_to_face_map,
                                     const Span<float3> face_normals,
                                     const Span<int> verts,
                                     MutableSpan<float3> vert_normals)
{
  threading::parallel_for(verts.index_range(), 1024, [&](const IndexRange range) {
    normals_calc_verts_simple(vert_to_face_map, face_normals, verts.slice(range), vert_normals);
  });
}

static void calc_node_vert_normals(const GroupedSpan<int> vert_to_face_map,
                                   const Span<float3> face_normals,
                                   const Span<MeshNode> nodes,
                                   const IndexMask &nodes_to_update,
                                   MutableSpan<float3> vert_normals)
{
  nodes_to_update.foreach_index(
      [&](const int i) {
        normals_calc_verts_simple(vert_to_face_map, face_normals, nodes[i].verts(), vert_normals);
      },
      exec_mode::grain_size(1));
}

/**
 * Gather the vertices of the tagged nodes that are owned by another node. They're deduplicated
 * because a vertex can be shared by more than two nodes, and to make the parallel writes in
 * #calc_shared_vert_normals thread-safe.
 */
static Vector<int> gather_shared_verts(const Span<MeshNode> nodes,
                                       const IndexMask &nodes_to_update,
                                       const int verts_num)
{
  PRF_scope_with_name("shared_verts", ProfileCategory::Core);
  int shared_verts_num = 0;
  nodes_to_update.foreach_index(
      [&](const int i) { shared_verts_num += nodes[i].shared_verts().size(); });

  /* Avoid the overhead of a mesh-sized BitVector when the final number of indices is very small.
   * Though that overhead is quite low, so our threshold to use a BitVector instead is low. */
  if (int64_t(shared_verts_num) * 1024 < verts_num) {
    VectorSet<int> verts;
    verts.reserve(shared_verts_num);
    nodes_to_update.foreach_index(
        [&](const int i) { verts.add_multiple(nodes[i].shared_verts()); });
    return verts.extract_vector();
  }

  Vector<int> verts;
  verts.reserve(shared_verts_num);
  BitVector<> visited(verts_num);
  nodes_to_update.foreach_index([&](const int i) {
    for (const int vert : nodes[i].shared_verts()) {
      MutableBitRef visited_vert = visited[vert];
      if (!visited_vert) {
        visited_vert.set();
        verts.append_unchecked(vert);
      }
    }
  });
  return verts;
}

#ifdef WITH_APPLE_CROSSPLATFORM
/** SHARiT: set by the GPU sculpting module for dense meshes (`sculpt_gpu_mesh.mm`): the face
 * normals of the nodes' faces and the vertex normals of all their vertices on the GPU, with the
 * CPU's math. False: not done (the CPU makes them). */
using MeshGpuNormalsFn = bool (*)(const Object &object_orig,
                                  Span<float3> positions,
                                  OffsetIndices<int> faces,
                                  Span<int> corner_verts,
                                  GroupedSpan<int> vert_to_face_map,
                                  Span<MeshNode> nodes,
                                  const IndexMask &nodes_to_update,
                                  MutableSpan<float3> face_normals,
                                  MutableSpan<float3> vert_normals);
MeshGpuNormalsFn mesh_gpu_normals = nullptr;
#endif

static void update_normals_mesh(Object &object_orig,
                                Object &object_eval,
                                const Span<MeshNode> nodes,
                                const IndexMask &nodes_to_update)
{
  PRF_scope(ProfileCategory::Core);
  /* Position changes are tracked on a per-node level, so all the vertex and face normals for every
   * affected node are recalculated.
   *
   * Node bounds are built from #MeshNode::all_verts(), and nodes are tagged whenever their bounds
   * intersect the changed region. Therefore every face touching a moved vertex is inside a tagged
   * node. Callers that tag nodes without a bounds intersection test must uphold the same
   * guarantee.
   *
   * A face normal only depends on the positions of its own vertices, so the faces of the tagged
   * nodes are exactly the faces with changed normals.
   *
   * A vertex normal depends on the normals of the surrounding faces though, so every vertex of
   * those faces changes, including vertices that didn't move themselves. Such a vertex is still
   * part of the tagged node containing the changed face, but only #MeshNode::verts() is
   * recalculated for each node, which skips the vertices owned by a different node. That owner may
   * not be tagged, since it doesn't necessarily contain a face touching a moved vertex. So the
   * shared vertices of the tagged nodes are gathered and updated separately. */
  Mesh &mesh = *id_cast<Mesh *>(object_orig.data);
  const Span<float3> positions = bke::pbvh::vert_positions_eval_from_eval(object_eval);
  const OffsetIndices faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const GroupedSpan<int> vert_to_face_map = mesh.vert_to_face_map();

  SharedCache<Vector<float3>> &vert_normals_cache = vert_normals_cache_eval_for_write(object_orig,
                                                                                      object_eval);
  SharedCache<Vector<float3>> &face_normals_cache = face_normals_cache_eval_for_write(object_orig,
                                                                                      object_eval);

#ifdef WITH_APPLE_CROSSPLATFORM
  /* SHARiT: the nodes' normals on the GPU when it takes them (all their vertices, so the shared
   * ones too). */
  if (mesh_gpu_normals && !face_normals_cache.is_dirty() && !vert_normals_cache.is_dirty()) {
    bool done = false;
    face_normals_cache.update([&](Vector<float3> &r_face_normals) {
      vert_normals_cache.update([&](Vector<float3> &r_vert_normals) {
        if (r_face_normals.size() == faces.size() && r_vert_normals.size() == positions.size()) {
          done = mesh_gpu_normals(object_orig,
                                  positions,
                                  faces,
                                  corner_verts,
                                  vert_to_face_map,
                                  nodes,
                                  nodes_to_update,
                                  r_face_normals,
                                  r_vert_normals);
        }
      });
    });
    if (done) {
      return;
    }
  }
#endif

  Vector<int> shared_verts;

  threading::parallel_invoke(
      [&]() {
        if (face_normals_cache.is_dirty()) {
          face_normals_cache.ensure([&](Vector<float3> &r_data) {
            r_data.resize(faces.size());
            bke::mesh::normals_calc_faces(positions, faces, corner_verts, r_data);
          });
        }
        else {
          face_normals_cache.update([&](Vector<float3> &r_data) {
            calc_node_face_normals(positions, faces, corner_verts, nodes, nodes_to_update, r_data);
          });
        }
      },
      [&]() { shared_verts = gather_shared_verts(nodes, nodes_to_update, positions.size()); });
  const Span<float3> face_normals = face_normals_cache.data();

  if (vert_normals_cache.is_dirty()) {
    vert_normals_cache.ensure([&](Vector<float3> &r_data) {
      r_data.resize(positions.size());
      mesh::normals_calc_verts(
          positions, faces, corner_verts, vert_to_face_map, face_normals, r_data);
    });
  }
  else {
    vert_normals_cache.update([&](Vector<float3> &r_data) {
      calc_node_vert_normals(vert_to_face_map, face_normals, nodes, nodes_to_update, r_data);
      /* Calculated after the node vertices on purpose: a shared vertex may also be owned by
       * another tagged node, in which case its normal is calculated twice rather than from two
       * threads at the same time. */
      calc_shared_vert_normals(vert_to_face_map, face_normals, shared_verts, r_data);
    });
  }
}

void Tree::update_normals(Object &object_orig, Object &object_eval)
{
  gpu_work_wait();
  /* -=S=-: the normals are written in place too (drawn from directly, as the positions). */
  direct_draw_wait();
  sculpt_timing::Scope timing(sculpt_timing::Normals);
  PRF_scope(ProfileCategory::Core);
  IndexMaskMemory memory;
  const IndexMask nodes_to_update = IndexMask::from_bits(normals_dirty_, memory);

  switch (this->type()) {
    case Type::Mesh: {
#ifdef WITH_APPLE_CROSSPLATFORM
      /* SHARiT (development, `undo_time_log_`): the normals update (nodes, time). */
      const bool time_log = SHARIT_DEV_SWITCH("undo_time_log_");
      const double t0 = time_log ? BLI_time_now_seconds() : 0.0;
#endif
      update_normals_mesh(object_orig, object_eval, this->nodes<MeshNode>(), nodes_to_update);
#ifdef WITH_APPLE_CROSSPLATFORM
      if (time_log && !nodes_to_update.is_empty()) {
        char line[96];
        SNPRINTF(line,
                 "update_normals mesh: %lld nodes %.3f ms",
                 (long long)nodes_to_update.size(),
                 (BLI_time_now_seconds() - t0) * 1e3);
        sculpt_debug_log(line);
      }
#endif
      break;
    }
    case Type::Grids: {
      SculptSession &ss = *object_orig.runtime->sculpt_session;
      SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
      MutableSpan<GridsNode> nodes = this->nodes<GridsNode>();
      IndexMaskMemory memory;
      /* Nodes moved in recorded tiles only are made in those tiles (#tag_positions_changed). */
      Map<int, BitVector<>> node_tiles;
      {
        std::lock_guard lock(g_grid_moves_lock);
        if (Map<int, BitVector<>> *tiles = g_normal_tiles.lookup_ptr(this)) {
          node_tiles = std::move(*tiles);
          tiles->clear();
        }
      }
      const int tiles_per_grid = grid_tiles(subdiv_ccg.grid_size) *
                                 grid_tiles(subdiv_ccg.grid_size);
      const IndexMask tile_nodes = IndexMask::from_predicate(
          nodes_to_update, memory, [&](const int i) {
            const BitVector<> *tiles = node_tiles.lookup_ptr(i);
            return tiles && tiles->size() == int64_t(nodes[i].grids().size()) * tiles_per_grid;
          });
      const IndexMask full_nodes = tile_nodes.complement(nodes_to_update, memory);
      Map<int, BitSpan> grid_tiles_map;
      tile_nodes.foreach_index([&](const int i) {
        const Span<int> grids = nodes[i].grids();
        const BitSpan tiles = node_tiles.lookup(i);
        for (const int k : grids.index_range()) {
          grid_tiles_map.add(grids[k],
                             tiles.slice(IndexRange(int64_t(k) * tiles_per_grid, tiles_per_grid)));
        }
      });
      const IndexMask full_faces = nodes_to_face_selection_grids(
          subdiv_ccg, nodes, full_nodes, memory);
      const IndexMask tile_faces = nodes_to_face_selection_grids(
          subdiv_ccg, nodes, tile_nodes, memory);
      subdiv_ccg_update_normals_in_tiles(subdiv_ccg, full_faces, tile_faces, grid_tiles_map);

      if (sculpt_debug_verify()) {
        std::string text = "update nodes:";
        nodes_to_update.foreach_index([&](const int i) { text += " " + std::to_string(i); });
        sculpt_debug_log(text.substr(0, 400).c_str());
      }
      if (sculpt_debug_verify() && tile_nodes.is_empty()) {
        char line[160];
        SNPRINTF(line,
                 "normals: 0 tile nodes, %lld whole nodes (of %lld to update)",
                 (long long)full_nodes.size(),
                 (long long)nodes_to_update.size());
        sculpt_debug_log(line);
      }
      if (sculpt_debug_verify() && !tile_nodes.is_empty()) {
        int64_t checked = 0, differ = 0, far = 0, moved = 0;
        float worst = 0.0f;
        tile_nodes.foreach_index([&](const int i) {
          for (const int grid : nodes[i].grids()) {
            subdiv_ccg_verify_grid_normals(subdiv_ccg, grid, checked, differ, far, worst);
          }
          const BitVector<> &tiles = node_tiles.lookup(i);
          for (const int64_t t : tiles.index_range()) {
            moved += tiles[t] ? 1 : 0;
          }
        });
        char line[256];
        SNPRINTF(line,
                 "normals: %lld tile nodes (%lld moved tiles), %lld whole nodes, checked %lld, "
                 "differ %lld (worst %g, over 1e-5 %lld)",
                 (long long)tile_nodes.size(),
                 (long long)moved,
                 (long long)full_nodes.size(),
                 (long long)checked,
                 (long long)differ,
                 worst,
                 (long long)far);
        sculpt_debug_log(line);
      }
      break;
    }
    case Type::BMesh: {
      bmesh_normals_update(*this, nodes_to_update);
      break;
    }
  }
  normals_dirty_.clear_and_shrink();
}

void update_normals(const Depsgraph &depsgraph, Object &object_orig, Tree &pbvh)
{
  BLI_assert(DEG_is_original(&object_orig));
  Object &object_eval = *DEG_get_evaluated(&depsgraph, &object_orig);
  pbvh.update_normals(object_orig, object_eval);
}

void update_normals_from_eval(Object &object_eval, Tree &pbvh)
{
  /* Updating the original object's mesh normals caches is necessary because we skip dependency
   * graph updates for sculpt deformations in some cases (so the evaluated object doesn't contain
   * their result), and also because (currently) sculpt deformations skip tagging the mesh normals
   * caches dirty. */
  Object &object_orig = *DEG_get_original(&object_eval);
  pbvh.update_normals(object_orig, object_eval);
}

void update_node_bounds_mesh(const Span<float3> positions, MeshNode &node)
{
  Bounds<float3> bounds = negative_bounds();
  for (const int vert : node.all_verts()) {
    math::min_max(positions[vert], bounds.min, bounds.max);
  }
  /* SHARiT (F3): the node's old and new bounds (they hold all of its faces), widened for the
   * normals around them. */
  sharit_damage::add_current(
      sharit_damage::moved_box_mesh(node.bounds_, bounds, node.all_verts().size()));
  node.bounds_ = bounds;
}

void record_grid_moved_tiles(const Span<int> grids, BitVector<> moved_tiles, const bool restored)
{
  if (grids.is_empty()) {
    return;
  }
  std::lock_guard lock(g_grid_moves_lock);
  merge_moved_tiles(g_grid_draw_moves, grids, moved_tiles);
  merge_moved_tiles(g_grid_normal_moves, grids, moved_tiles);
  if (!restored) {
    GridMovedTiles *stroke = g_grid_stroke_moves.lookup_ptr(grids.data());
    if (!stroke || stroke->grids_num != -1) {
      merge_moved_tiles(g_grid_stroke_moves, grids, moved_tiles);
    }
  }
  merge_moved_tiles(g_grid_moves, grids, moved_tiles);
}

void clear_grid_moved_tiles()
{
  std::lock_guard lock(g_grid_moves_lock);
  g_grid_moves.clear();
  g_grid_draw_moves.clear();
  g_grid_normal_moves.clear();
  g_grid_stroke_moves.clear();
}

std::optional<BitVector<>> peek_grid_moved_tiles(const Span<int> grids, const int64_t tiles_num)
{
  if (grids.is_empty()) {
    return std::nullopt;
  }
  std::lock_guard lock(g_grid_moves_lock);
  const GridMovedTiles *record = g_grid_moves.lookup_ptr(grids.data());
  if (!record || record->grids_num != grids.size() || record->tiles.size() != tiles_num) {
    return std::nullopt;
  }
  return record->tiles;
}

GridStrokeMoves take_grid_stroke_moves(const Span<int> grids,
                                       const int64_t tiles_num,
                                       BitVector<> &r_moved_tiles)
{
  if (grids.is_empty()) {
    return GridStrokeMoves::Unknown;
  }
  std::lock_guard lock(g_grid_moves_lock);
  std::optional<GridMovedTiles> record = g_grid_stroke_moves.pop_try(grids.data());
  if (!record) {
    return GridStrokeMoves::None;
  }
  if (record->grids_num != grids.size() || record->tiles.size() != tiles_num) {
    return GridStrokeMoves::Unknown;
  }
  r_moved_tiles = std::move(record->tiles);
  return GridStrokeMoves::Tiles;
}

static std::optional<GridMovedTiles> take_grid_moved_tiles(const Span<int> grids)
{
  std::lock_guard lock(g_grid_moves_lock);
  if (grids.is_empty()) {
    return std::nullopt;
  }
  std::optional<GridMovedTiles> record = g_grid_moves.pop_try(grids.data());
  if (record && record->grids_num != grids.size()) {
    return std::nullopt;
  }
  return record;
}

/** Notes a write of the node's #GridsNode::tile_bounds_ (#GridsNode::tile_bounds_version_). */
static void tile_bounds_written(const GridsNode &node)
{
  static std::atomic<uint64_t> counter = 0;
  const_cast<GridsNode &>(node).tile_bounds_version_ = ++counter;
}

static Bounds<float3> tile_bounds_calc(const Span<float3> grid_positions,
                                       const int grid_size,
                                       const int tiles,
                                       const int tile)
{
  const int quads = grid_size - 1;
  const int x0 = (tile % tiles) * GRID_TILE, y0 = (tile / tiles) * GRID_TILE;
  const int x1 = std::min(x0 + GRID_TILE, quads), y1 = std::min(y0 + GRID_TILE, quads);
  Bounds<float3> bounds = negative_bounds();
  for (int y = y0; y <= y1; y++) {
    for (int x = x0; x <= x1; x++) {
      math::min_max(grid_positions[y * grid_size + x], bounds.min, bounds.max);
    }
  }
  return bounds;
}


bool sculpt_debug_verify()
{
#ifdef WITH_APPLE_CROSSPLATFORM
  /* The shared switch cache (watched folder, never read on the caller's thread, suffixes compared
   * as numbers), the same rule as the other switches. */
  return SHARIT_DEV_SWITCH("sculpt_verify_");
#endif
  /* Looked at again every few seconds (the switch can change while the app runs), on a
   * background thread: listing the Documents folder (hundreds of files on test devices) takes
   * milliseconds, which must never land inside a brush dab. Callers get the last known value. */
  static std::atomic<double> next_check = 0.0;
  static std::atomic<bool> verify_cached = false;
  static std::atomic<bool> refreshing = false;
  const double now = BLI_time_now_seconds();
  if (now >= next_check.load() && !refreshing.exchange(true)) {
    next_check = now + 3.0;
    std::thread([] {
      verify_cached = [] {
        char path[FILE_MAX];
        if (!BKE_appdir_folder_documents(path)) {
          return false;
        }
        /* The newest `sculpt_verify_<n>` by name decides (files copied to the device can't be
         * replaced): "on" checks. Names only (no stat per file). */
        std::string newest;
        if (DIR *dir = opendir(path)) {
          while (const dirent *entry = readdir(dir)) {
            const char *name = entry->d_name;
            if (STRPREFIX(name, "sculpt_verify_") && (newest.empty() || newest < name)) {
              newest = name;
            }
          }
          closedir(dir);
        }
        if (newest.empty()) {
          return false;
        }
        char flag[FILE_MAX];
        BLI_path_join(flag, sizeof(flag), path, newest.c_str());
        char content[8] = "";
        if (FILE *f = BLI_fopen(flag, "r")) {
          const size_t n = fread(content, 1, sizeof(content) - 1, f);
          content[n] = '\0';
          fclose(f);
        }
        return bool(STRPREFIX(content, "on"));
      }();
      refreshing = false;
    }).detach();
  }
  return verify_cached.load();
}

void sculpt_debug_log(const char *line)
{
  char path[FILE_MAX];
  if (!BKE_appdir_folder_documents(path)) {
    return;
  }
  char file[FILE_MAX];
  BLI_path_join(file, sizeof(file), path, "sculpt_verify.log");
  static std::mutex lock;
  std::lock_guard guard(lock);
  if (FILE *f = BLI_fopen(file, "a")) {
    fputs(line, f);
    fputc('\n', f);
    fclose(f);
  }
}

void ensure_grid_tile_bounds(const int grid_area,
                             const Span<float3> positions,
                             const GridsNode &node)
{
  const Span<int> grids = node.grids();
  const int grid_size = int(std::lround(std::sqrt(double(grid_area))));
  const int tiles = grid_tiles(grid_size);
  const int64_t tiles_per_grid = int64_t(tiles) * tiles;
  const int64_t tile_count = int64_t(grids.size()) * tiles_per_grid;
  if (node.tile_bounds_.size() == tile_count) {
    return;
  }
  /* A cache of the positions (not part of the node's state). */
  Array<Bounds<float3>, 0> &tile_bounds = const_cast<GridsNode &>(node).tile_bounds_;
  tile_bounds.reinitialize(tile_count);
  threading::parallel_for(IndexRange(tile_count), 64, [&](const IndexRange range) {
    for (const int64_t t : range) {
      const int grid = grids[t / tiles_per_grid];
      tile_bounds[t] = tile_bounds_calc(positions.slice(bke::ccg::grid_range(grid_area, grid)),
                                        grid_size,
                                        tiles,
                                        int(t % tiles_per_grid));
    }
  });
  tile_bounds_written(node);
}

void update_node_bounds_grids(const int grid_area, const Span<float3> positions, GridsNode &node)
{
  const Span<int> grids = node.grids();
  const int grid_size = int(std::lround(std::sqrt(double(grid_area))));
  const int tiles = grid_tiles(grid_size);
  const int64_t tiles_per_grid = int64_t(tiles) * tiles;
  const int64_t tile_count = int64_t(grids.size()) * tiles_per_grid;

  /* A brush moved some tiles (and the node's tiles are known): make only those again. */
  std::optional<GridMovedTiles> moved = take_grid_moved_tiles(grids);
  if (moved && moved->tiles.size() == tile_count && node.tile_bounds_.size() == tile_count) {
    MutableSpan<Bounds<float3>> tile_bounds = node.tile_bounds_;
    Bounds<float3> damage = negative_bounds();
    for (const int64_t t : IndexRange(tile_count)) {
      if (moved->tiles[t]) {
        const int grid = grids[t / tiles_per_grid];
        const Bounds<float3> old_tile = tile_bounds[t];
        tile_bounds[t] = tile_bounds_calc(positions.slice(bke::ccg::grid_range(grid_area, grid)),
                                          grid_size,
                                          tiles,
                                          int(t % tiles_per_grid));
        /* SHARiT (F3). */
        const Bounds<float3> box = sharit_damage::moved_box(old_tile, tile_bounds[t]);
        damage = Bounds<float3>{math::min(damage.min, box.min), math::max(damage.max, box.max)};
      }
    }
    sharit_damage::add_current(damage);
    tile_bounds_written(node);
    Bounds<float3> bounds = negative_bounds();
    for (const Bounds<float3> &tile : tile_bounds) {
      math::min_max(tile.min, bounds.min, bounds.max);
      math::min_max(tile.max, bounds.min, bounds.max);
    }
    node.bounds_ = bounds;
    return;
  }

  /* Anything else: all of the node's vertices, in parallel (at high multires levels a node is
   * one grid of hundreds of thousands of vertices, and a brush touches only a few nodes). The
   * tiles are out of date: the next ray to reach the node makes them again
   * (#node_raycast_grids). */
  /* SHARiT (F3): the node's old and new bounds go in the damage. */
  const Bounds<float3> old_node_bounds = node.bounds_;
  node.tile_bounds_ = {};
  tile_bounds_written(node);
  node.bounds_ = threading::parallel_reduce(
      IndexRange(int64_t(grids.size()) * grid_area),
      1 << 14,
      negative_bounds(),
      [&](const IndexRange range, Bounds<float3> bounds) {
        int64_t i = range.first();
        while (i <= range.last()) {
          const int grid_i = int(i / grid_area);
          const int offset = int(i % grid_area);
          const int count = int(std::min<int64_t>(grid_area - offset, range.last() - i + 1));
          const Span<float3> part = positions.slice(
              bke::ccg::grid_range(grid_area, grids[grid_i]).slice(offset, count));
          for (const float3 &position : part) {
            math::min_max(position, bounds.min, bounds.max);
          }
          i += count;
        }
        return bounds;
      },
      [](const Bounds<float3> &a, const Bounds<float3> &b) {
        return Bounds<float3>{math::min(a.min, b.min), math::max(a.max, b.max)};
      });
  sharit_damage::add_current(old_node_bounds);
  sharit_damage::add_current(node.bounds_);
}

void set_grid_tile_bounds(GridsNode &node, const Span<int64_t> tiles, const Span<float> bounds)
{
  take_grid_moved_tiles(node.grids());
  MutableSpan<Bounds<float3>> tile_bounds = node.tile_bounds_;
  Bounds<float3> damage = negative_bounds();
  for (const int64_t i : tiles.index_range()) {
    const float *b = &bounds[i * 6];
    const Bounds<float3> old_tile = tile_bounds[tiles[i]];
    tile_bounds[tiles[i]] = Bounds<float3>{float3(b[0], b[1], b[2]), float3(b[3], b[4], b[5])};
    /* SHARiT (F3). */
    const Bounds<float3> box = sharit_damage::moved_box(old_tile, tile_bounds[tiles[i]]);
    damage = Bounds<float3>{math::min(damage.min, box.min), math::max(damage.max, box.max)};
  }
  sharit_damage::add_current(damage);
  tile_bounds_written(node);
  Bounds<float3> node_bounds = negative_bounds();
  for (const Bounds<float3> &tile : tile_bounds) {
    math::min_max(tile.min, node_bounds.min, node_bounds.max);
    math::min_max(tile.max, node_bounds.min, node_bounds.max);
  }
  node.bounds_ = node_bounds;
}

void update_node_bounds_bmesh(BMeshNode &node)
{
  Bounds<float3> bounds = negative_bounds();
  for (const BMVert *vert : node.bm_unique_verts_) {
    math::min_max(float3(vert->co), bounds.min, bounds.max);
  }
  for (const BMVert *vert : node.bm_other_verts_) {
    math::min_max(float3(vert->co), bounds.min, bounds.max);
  }
  node.bounds_ = bounds;
}

void Tree::flush_bounds_to_parents()
{
  IndexMaskMemory memory;
  const IndexMask node_mask = IndexMask::from_bits(bounds_dirty_, memory);

  std::visit(
      [&](auto &nodes) {
        Set<int> nodes_to_update;
        nodes_to_update.reserve(node_mask.size());

        node_mask.foreach_index([&](int i) {
          if (std::optional<int> parent = nodes[i].parent()) {
            nodes_to_update.add(*parent);
          }
        });

        while (!nodes_to_update.is_empty()) {
          const int node_index = *nodes_to_update.begin();
          nodes_to_update.remove(node_index);

          auto &node = nodes[node_index];
          const Bounds<float3> old_bounds = node.bounds_;

          const Bounds<float3> bounds1 = nodes[node.children_offset_].bounds_;
          const Bounds<float3> bounds2 = nodes[node.children_offset_ + 1].bounds_;
          node.bounds_ = bounds::merge(bounds1, bounds2);

          const std::optional<int> parent = node.parent();
          const bool bounds_changed = node.bounds_.min != old_bounds.min ||
                                      node.bounds_.max != old_bounds.max;

          if (bounds_changed && parent) {
            nodes_to_update.add(*parent);
          }
        }
      },
      this->nodes_);
  bounds_dirty_.clear_and_shrink();
}

void Tree::update_bounds_mesh(const Span<float3> vert_positions)
{
  sculpt_timing::Scope timing(sculpt_timing::Bounds);
  IndexMaskMemory memory;
  const IndexMask nodes_to_update = IndexMask::from_bits(bounds_dirty_, memory);
  if (nodes_to_update.is_empty()) {
    return;
  }
  MutableSpan<MeshNode> nodes = this->nodes<MeshNode>();
#ifdef WITH_APPLE_CROSSPLATFORM
  const bool time_log = SHARIT_DEV_SWITCH("undo_time_log_");
  const double t0 = time_log ? BLI_time_now_seconds() : 0.0;
#endif
#ifdef WITH_APPLE_CROSSPLATFORM
  /* SHARiT: bounds an undo or redo knows (#sharit_preset), without reading the vertices. */
  const bool presets = sharit_preset::any(*this);
  const bool verify_presets = presets && sculpt_debug_verify();
  std::atomic<int64_t> preset_used = 0, preset_mismatch = 0;
#endif
  nodes_to_update.foreach_index(
      [&](const int i) {
#ifdef WITH_APPLE_CROSSPLATFORM
        if (presets) {
          if (const Bounds<float3> *preset = sharit_preset::find(*this, i)) {
            preset_used++;
            if (verify_presets) {
              Bounds<float3> computed = negative_bounds();
              for (const int vert : nodes[i].all_verts()) {
                math::min_max(vert_positions[vert], computed.min, computed.max);
              }
              if (computed.min != preset->min || computed.max != preset->max) {
                preset_mismatch++;
                update_node_bounds_mesh(vert_positions, nodes[i]);
                return;
              }
            }
            sharit_damage::add_current(sharit_damage::moved_box_mesh(
                nodes[i].bounds_, *preset, nodes[i].all_verts().size()));
            nodes[i].bounds_ = *preset;
            return;
          }
        }
#endif
        update_node_bounds_mesh(vert_positions, nodes[i]);
      },
      exec_mode::grain_size(1));
#ifdef WITH_APPLE_CROSSPLATFORM
  if (presets) {
    sharit_preset::clear();
    if (verify_presets) {
      char line[128];
      SNPRINTF(line,
               "preset bounds: %lld of %lld nodes preset, %lld mismatched",
               (long long)preset_used.load(),
               (long long)nodes_to_update.size(),
               (long long)preset_mismatch.load());
      sculpt_debug_log(line);
    }
  }
  const double t1 = time_log ? BLI_time_now_seconds() : 0.0;
#endif
  this->flush_bounds_to_parents();
#ifdef WITH_APPLE_CROSSPLATFORM
  if (time_log) {
    char line[128];
    SNPRINTF(line,
             "update_bounds_mesh: %lld nodes %.3f ms, parents %.3f ms",
             (long long)nodes_to_update.size(),
             (t1 - t0) * 1e3,
             (BLI_time_now_seconds() - t1) * 1e3);
    sculpt_debug_log(line);
  }
#endif
}

void Tree::update_bounds_grids(const Span<float3> positions, const int grid_area)
{
  sculpt_timing::Scope timing(sculpt_timing::Bounds);
  IndexMaskMemory memory;
  const IndexMask nodes_to_update = IndexMask::from_bits(bounds_dirty_, memory);
  if (nodes_to_update.is_empty()) {
    return;
  }
  MutableSpan<GridsNode> nodes = this->nodes<GridsNode>();
  nodes_to_update.foreach_index(
      [&](const int i) { update_node_bounds_grids(grid_area, positions, nodes[i]); },
      exec_mode::grain_size(1));
  this->flush_bounds_to_parents();
}

void Tree::update_bounds_bmesh(const BMesh & /*bm*/)
{
  IndexMaskMemory memory;
  const IndexMask nodes_to_update = IndexMask::from_bits(bounds_dirty_, memory);
  if (nodes_to_update.is_empty()) {
    return;
  }
  MutableSpan<BMeshNode> nodes = this->nodes<BMeshNode>();
  nodes_to_update.foreach_index([&](const int i) { update_node_bounds_bmesh(nodes[i]); },
                                exec_mode::grain_size(1));
  this->flush_bounds_to_parents();
}

void Tree::update_bounds(const Depsgraph &depsgraph, const Object &object)
{
  PRF_scope(ProfileCategory::Core);
#ifdef WITH_APPLE_CROSSPLATFORM
  /* SHARiT (development, `undo_time_log_`): the parts of a bounds update. */
  const bool time_log = this->type() == Type::Mesh && SHARIT_DEV_SWITCH("undo_time_log_");
  const double t0 = time_log ? BLI_time_now_seconds() : 0.0;
  const int64_t dirty_num = time_log ? int64_t(bounds_dirty_.size()) : 0;
  int64_t dirty_set = 0;
  if (time_log) {
    IndexMaskMemory memory;
    dirty_set = IndexMask::from_bits(bounds_dirty_, memory).size();
  }
#endif
  gpu_work_wait();
#ifdef WITH_APPLE_CROSSPLATFORM
  const double t1 = time_log ? BLI_time_now_seconds() : 0.0;
#endif
  /* SHARiT (F3): the node bounds updates below add what moved to the object's damage. */
  sharit_damage::Scope damage_scope(object);
  switch (this->type()) {
    case Type::Mesh: {
      const Span<float3> positions = bke::pbvh::vert_positions_eval(depsgraph, object);
#ifdef WITH_APPLE_CROSSPLATFORM
      const double t2 = time_log ? BLI_time_now_seconds() : 0.0;
#endif
      this->update_bounds_mesh(positions);
#ifdef WITH_APPLE_CROSSPLATFORM
      if (time_log) {
        char line[192];
        SNPRINTF(line,
                 "update_bounds mesh: %lld dirty of %lld: gpu wait %.3f positions %.3f nodes+flush "
                 "%.3f ms",
                 (long long)dirty_set,
                 (long long)dirty_num,
                 (t1 - t0) * 1e3,
                 (t2 - t1) * 1e3,
                 (BLI_time_now_seconds() - t2) * 1e3);
        sculpt_debug_log(line);
      }
#endif
      break;
    }
    case Type::Grids: {
      const SculptSession &ss = *object.runtime->sculpt_session;
      const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
      this->update_bounds_grids(subdiv_ccg.positions, subdiv_ccg.grid_area);
      break;
    }
    case Type::BMesh: {
      const SculptSession &ss = *object.runtime->sculpt_session;
      this->update_bounds_bmesh(*ss.bm);
      break;
    }
  }
}

void store_bounds_orig(Tree &pbvh)
{
  std::visit(
      [](auto &nodes) {
        threading::parallel_for(nodes.index_range(), 256, [&](const IndexRange range) {
          for (const int i : range) {
            nodes[i].bounds_orig_ = nodes[i].bounds_;
          }
        });
      },
      pbvh.nodes_);
}

void node_update_mask_mesh(const Span<float> mask, MeshNode &node)
{
  const Span<int> verts = node.all_verts();
  const bool fully_masked = std::all_of(
      verts.begin(), verts.end(), [&](const int vert) { return mask[vert] == 1.0f; });
  const bool fully_unmasked = std::all_of(
      verts.begin(), verts.end(), [&](const int vert) { return mask[vert] <= 0.0f; });
  SET_FLAG_FROM_TEST(node.flag_, fully_masked, Node::FullyMasked);
  SET_FLAG_FROM_TEST(node.flag_, fully_unmasked, Node::FullyUnmasked);
}

void update_mask_mesh(const Mesh &mesh, const IndexMask &node_mask, Tree &pbvh)
{
  const MutableSpan<MeshNode> nodes = pbvh.nodes<MeshNode>();
  const AttributeAccessor attributes = mesh.attributes();
  const VArraySpan<float> mask = *attributes.lookup<float>(".sculpt_mask", AttrDomain::Point);
  if (mask.is_empty()) {
    node_mask.foreach_index([&](const int i) {
      nodes[i].flag_ &= ~Node::FullyMasked;
      nodes[i].flag_ |= Node::FullyUnmasked;
    });
    return;
  }

  node_mask.foreach_index([&](const int i) { node_update_mask_mesh(mask, nodes[i]); },
                          exec_mode::grain_size(1));
}

void node_update_mask_grids(const CCGKey &key, const Span<float> masks, GridsNode &node)
{
  bool fully_masked = true;
  bool fully_unmasked = true;
  for (const int grid : node.grids()) {
    for (const float mask : masks.slice(bke::ccg::grid_range(key, grid))) {
      fully_masked &= mask == 1.0f;
      fully_unmasked &= mask <= 0.0f;
    }
  }
  SET_FLAG_FROM_TEST(node.flag_, fully_masked, Node::FullyMasked);
  SET_FLAG_FROM_TEST(node.flag_, fully_unmasked, Node::FullyUnmasked);
}

void update_mask_grids(const SubdivCCG &subdiv_ccg, const IndexMask &node_mask, Tree &pbvh)
{
  const MutableSpan<GridsNode> nodes = pbvh.nodes<GridsNode>();
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  if (subdiv_ccg.masks.is_empty()) {
    node_mask.foreach_index([&](const int i) {
      nodes[i].flag_ &= ~Node::FullyMasked;
      nodes[i].flag_ |= Node::FullyUnmasked;
    });
    return;
  }

  node_mask.foreach_index(
      [&](const int i) { node_update_mask_grids(key, subdiv_ccg.masks, nodes[i]); },
      exec_mode::grain_size(1));
}

void node_update_mask_bmesh(const int mask_offset, BMeshNode &node)
{
  BLI_assert(mask_offset != -1);
  bool fully_masked = true;
  bool fully_unmasked = true;
  for (const BMVert *vert : node.bm_unique_verts_) {
    fully_masked &= BM_ELEM_CD_GET_FLOAT(vert, mask_offset) == 1.0f;
    fully_unmasked &= BM_ELEM_CD_GET_FLOAT(vert, mask_offset) <= 0.0f;
  }
  for (const BMVert *vert : node.bm_other_verts_) {
    fully_masked &= BM_ELEM_CD_GET_FLOAT(vert, mask_offset) == 1.0f;
    fully_unmasked &= BM_ELEM_CD_GET_FLOAT(vert, mask_offset) <= 0.0f;
  }
  SET_FLAG_FROM_TEST(node.flag_, fully_masked, Node::FullyMasked);
  SET_FLAG_FROM_TEST(node.flag_, fully_unmasked, Node::FullyUnmasked);
}

void update_mask_bmesh(const BMesh &bm, const IndexMask &node_mask, Tree &pbvh)
{
  const MutableSpan<BMeshNode> nodes = pbvh.nodes<BMeshNode>();
  const int offset = CustomData_get_offset_named(&bm.vdata, CD_PROP_FLOAT, ".sculpt_mask");
  if (offset == -1) {
    node_mask.foreach_index([&](const int i) {
      nodes[i].flag_ &= ~Node::FullyMasked;
      nodes[i].flag_ |= Node::FullyUnmasked;
    });
    return;
  }

  node_mask.foreach_index([&](const int i) { node_update_mask_bmesh(offset, nodes[i]); },
                          exec_mode::grain_size(1));
}

void node_update_visibility_mesh(const Span<bool> hide_vert, MeshNode &node)
{
  BLI_assert(!hide_vert.is_empty());
  const Span<int> verts = node.all_verts();
  const bool fully_hidden = std::all_of(
      verts.begin(), verts.end(), [&](const int vert) { return hide_vert[vert]; });
  SET_FLAG_FROM_TEST(node.flag_, fully_hidden, Node::FullyHidden);
}

static void update_visibility_faces(const Mesh &mesh,
                                    const MutableSpan<MeshNode> nodes,
                                    const IndexMask &node_mask)
{
  const AttributeAccessor attributes = mesh.attributes();
  const VArraySpan<bool> hide_vert = *attributes.lookup<bool>(".hide_vert", AttrDomain::Point);
  if (hide_vert.is_empty()) {
    node_mask.foreach_index([&](const int i) { nodes[i].flag_ &= ~Node::FullyHidden; });
    return;
  }

  node_mask.foreach_index([&](const int i) { node_update_visibility_mesh(hide_vert, nodes[i]); },
                          exec_mode::grain_size(1));
}

void node_update_visibility_grids(const BitGroupVector<> &grid_hidden, GridsNode &node)
{
  BLI_assert(!grid_hidden.is_empty());
  const bool fully_hidden = std::none_of(
      node.prim_indices_.begin(), node.prim_indices_.end(), [&](const int grid) {
        return bits::any_bit_unset(grid_hidden[grid]);
      });
  SET_FLAG_FROM_TEST(node.flag_, fully_hidden, Node::FullyHidden);
}

static void update_visibility_grids(const SubdivCCG &subdiv_ccg,
                                    const MutableSpan<GridsNode> nodes,
                                    const IndexMask &node_mask)
{
  const BitGroupVector<> &grid_hidden = subdiv_ccg.grid_hidden;
  if (grid_hidden.is_empty()) {
    node_mask.foreach_index([&](const int i) { nodes[i].flag_ &= ~Node::FullyHidden; });
    return;
  }

  node_mask.foreach_index(
      [&](const int i) { node_update_visibility_grids(grid_hidden, nodes[i]); },
      exec_mode::grain_size(1));
}

void node_update_visibility_bmesh(BMeshNode &node)
{
  const bool unique_hidden = std::all_of(
      node.bm_unique_verts_.begin(), node.bm_unique_verts_.end(), [&](const BMVert *vert) {
        return BM_elem_flag_test(vert, BM_ELEM_HIDDEN);
      });
  const bool other_hidden = std::all_of(
      node.bm_other_verts_.begin(), node.bm_other_verts_.end(), [&](const BMVert *vert) {
        return BM_elem_flag_test(vert, BM_ELEM_HIDDEN);
      });
  SET_FLAG_FROM_TEST(node.flag_, unique_hidden && other_hidden, Node::FullyHidden);
}

static void update_visibility_bmesh(const MutableSpan<BMeshNode> nodes, const IndexMask &node_mask)
{
  node_mask.foreach_index([&](const int i) { node_update_visibility_bmesh(nodes[i]); },
                          exec_mode::grain_size(1));
}

void Tree::update_visibility(const Object &object)
{
  PRF_scope(ProfileCategory::Core);
  IndexMaskMemory memory;
  const IndexMask node_mask = IndexMask::from_bits(visibility_dirty_, memory);
  if (node_mask.is_empty()) {
    return;
  }
  visibility_dirty_.clear_and_shrink();
  switch (this->type()) {
    case Type::Mesh: {
      const Mesh &mesh = *id_cast<const Mesh *>(object.data);
      update_visibility_faces(mesh, this->nodes<MeshNode>(), node_mask);
      break;
    }
    case Type::Grids: {
      const SculptSession &ss = *object.runtime->sculpt_session;
      update_visibility_grids(*ss.subdiv_ccg, this->nodes<GridsNode>(), node_mask);
      break;
    }
    case Type::BMesh: {
      update_visibility_bmesh(this->nodes<BMeshNode>(), node_mask);
      break;
    }
  }
}

int count_grid_quads(const BitGroupVector<> &grid_hidden,
                     const Span<int> grid_indices,
                     int gridsize,
                     int display_gridsize)
{
  const int gridarea = (gridsize - 1) * (gridsize - 1);
  if (grid_hidden.is_empty()) {
    return gridarea * grid_indices.size();
  }

  /* grid hidden layer is present, so have to check each grid for
   * visibility */

  int depth1 = int(log2(double(gridsize) - 1.0) + DBL_EPSILON);
  int depth2 = int(log2(double(display_gridsize) - 1.0) + DBL_EPSILON);

  int skip = depth2 < depth1 ? 1 << (depth1 - depth2 - 1) : 1;

  int totquad = 0;
  for (const int grid : grid_indices) {
    const BoundedBitSpan gh = grid_hidden[grid];
    /* grid hidden are present, have to check each element */
    for (int y = 0; y < gridsize - skip; y += skip) {
      for (int x = 0; x < gridsize - skip; x += skip) {
        if (!BKE_paint_is_grid_face_hidden(gh, gridsize, x, y)) {
          totquad++;
        }
      }
    }
  }

  return totquad;
}

}  // namespace bke::pbvh

namespace bke::pbvh {

IndexMask nodes_to_face_selection_grids(const SubdivCCG &subdiv_ccg,
                                        const Span<GridsNode> nodes,
                                        const IndexMask &nodes_mask,
                                        IndexMaskMemory &memory)
{
  const Span<int> grid_to_face_map = subdiv_ccg.grid_to_face_map;
  /* Using a #VectorSet for index deduplication would also work, but the performance gets much
   * worse with large selections since the loop would be single-threaded. A boolean array has an
   * overhead regardless of selection size, but that is small. */
  Array<bool> faces_to_update(subdiv_ccg.faces.size(), false);
  nodes_mask.foreach_index(
      [&](const int i) {
        for (const int grid : nodes[i].grids()) {
          faces_to_update[grid_to_face_map[grid]] = true;
        }
      },
      exec_mode::grain_size(1));
  return IndexMask::from_bools(faces_to_update, memory);
}

Bounds<float3> bounds_get(const Tree &pbvh)
{
  return std::visit(
      [](auto &nodes) -> Bounds<float3> {
        if (nodes.is_empty()) {
          return Bounds<float3>(float3(0));
        }
        return nodes.first().bounds_;
      },
      pbvh.nodes_);
}

}  // namespace bke::pbvh

/***************************** Node Access ***********************************/

void BKE_pbvh_mark_rebuild_pixels(bke::pbvh::Tree &pbvh)
{
  if (pbvh.pixels_) {
    pbvh.pixels_->flags.dirty = true;
  }
}

void BKE_pbvh_node_fully_hidden_set(bke::pbvh::Node &node, int fully_hidden)
{
  BLI_assert(node.flag_ & bke::pbvh::Node::Leaf);

  if (fully_hidden) {
    node.flag_ |= bke::pbvh::Node::FullyHidden;
  }
  else {
    node.flag_ &= ~bke::pbvh::Node::FullyHidden;
  }
}

bool BKE_pbvh_node_fully_hidden_get(const bke::pbvh::Node &node)
{
  return (node.flag_ & bke::pbvh::Node::Leaf) && (node.flag_ & bke::pbvh::Node::FullyHidden);
}

void BKE_pbvh_node_fully_masked_set(bke::pbvh::Node &node, int fully_masked)
{
  BLI_assert(node.flag_ & bke::pbvh::Node::Leaf);

  if (fully_masked) {
    node.flag_ |= bke::pbvh::Node::FullyMasked;
  }
  else {
    node.flag_ &= ~bke::pbvh::Node::FullyMasked;
  }
}

bool BKE_pbvh_node_fully_masked_get(const bke::pbvh::Node &node)
{
  return (node.flag_ & bke::pbvh::Node::Leaf) && (node.flag_ & bke::pbvh::Node::FullyMasked);
}

void BKE_pbvh_node_fully_unmasked_set(bke::pbvh::Node &node, int fully_masked)
{
  BLI_assert(node.flag_ & bke::pbvh::Node::Leaf);

  if (fully_masked) {
    node.flag_ |= bke::pbvh::Node::FullyUnmasked;
  }
  else {
    node.flag_ &= ~bke::pbvh::Node::FullyUnmasked;
  }
}

bool BKE_pbvh_node_fully_unmasked_get(const bke::pbvh::Node &node)
{
  return (node.flag_ & bke::pbvh::Node::Leaf) && (node.flag_ & bke::pbvh::Node::FullyUnmasked);
}

namespace bke::pbvh {

Span<int> node_face_indices_calc_grids(const SubdivCCG &subdiv_ccg,
                                       const GridsNode &node,
                                       Vector<int> &faces)
{
  faces.clear();
  const Span<int> grid_to_face_map = subdiv_ccg.grid_to_face_map;
  int prev_face = -1;
  for (const int grid : node.grids()) {
    const int face = grid_to_face_map[grid];
    if (face != prev_face) {
      faces.append(face);
      prev_face = face;
    }
  }
  return faces.as_span();
}

}  // namespace bke::pbvh

void BKE_pbvh_node_get_bm_orco_data(const bke::pbvh::BMeshNode &node,
                                    Span<float3> &r_orig_positions,
                                    Span<int3> &r_orig_tris)
{
  r_orig_positions = node.orig_positions_;
  r_orig_tris = node.orig_tris_;
}

/********************************* Ray-cast ***********************************/

namespace bke::pbvh {

static void (*gpu_work_wait_fn)(bool) = nullptr;
static void (*gpu_work_wait_mesh_fn)(bool) = nullptr;
static void (*gpu_ray_wait_fn)(const Tree &, const float3 &, const float3 &, bool) = nullptr;

void set_gpu_work_wait(void (*fn)(bool positions_will_change))
{
  gpu_work_wait_fn = fn;
}

void set_gpu_work_wait_mesh(void (*fn)(bool positions_will_change))
{
  gpu_work_wait_mesh_fn = fn;
}

static double (*direct_draw_wait_fn)() = nullptr;

void set_direct_draw_wait(double (*fn)())
{
  direct_draw_wait_fn = fn;
}

void direct_draw_wait()
{
  if (direct_draw_wait_fn == nullptr || SHARIT_DEV_SWITCH("direct_wait_off_")) {
    return;
  }
  const double waited_ms = direct_draw_wait_fn();
  if (waited_ms > 0.0 && sculpt_timing::enabled()) {
    sculpt_timing::g_totals.direct_waits++;
    sculpt_timing::g_totals.direct_wait_seconds += waited_ms / 1000.0;
  }
}

void gpu_work_wait(const bool positions_will_change)
{
  if (gpu_work_wait_fn) {
    gpu_work_wait_fn(positions_will_change);
  }
  if (gpu_work_wait_mesh_fn) {
    gpu_work_wait_mesh_fn(positions_will_change);
  }
}

void set_gpu_ray_wait(void (*fn)(const Tree &pbvh,
                                 const float3 &ray_start,
                                 const float3 &ray_normal,
                                 bool nearest))
{
  gpu_ray_wait_fn = fn;
}

void gpu_ray_wait(const Tree &pbvh,
                  const float3 &ray_start,
                  const float3 &ray_normal,
                  const bool nearest)
{
  if (gpu_ray_wait_fn) {
    gpu_ray_wait_fn(pbvh, ray_start, ray_normal, nearest);
  }
}

struct RaycastData {
  IsectRayAABB_Precalc ray;
  bool original;
};

static std::optional<float> ray_aabb_intersect(const Node &node, const RaycastData &rcd)
{
  const Bounds<float3> &bounds = rcd.original ? node.bounds_orig_ : node.bounds_;
  float distance;
  if (!isect_ray_aabb_v3(&rcd.ray, bounds.min, bounds.max, &distance)) {
    return std::nullopt;
  }
  return distance;
}

void raycast(Tree &pbvh,
             const FunctionRef<void(Node &node, float *distance)> hit_fn,
             const float3 &ray_start,
             const float3 &ray_normal,
             bool original)
{
  PRF_scope(ProfileCategory::Core);
  /* Against the original positions (a stroke's undo copies, and nodes nothing moved) the queued
   * GPU work doesn't matter; otherwise it must be done. */
  if (!original) {
    gpu_work_wait();
  }
  else {
    gpu_ray_wait(pbvh, ray_start, ray_normal, false);
  }
  RaycastData rcd;

  isect_ray_aabb_v3_precalc(&rcd.ray, ray_start, ray_normal);
  rcd.original = original;

  search_callback_occluded(
      pbvh, [&](const Node &node) { return ray_aabb_intersect(node, rcd); }, hit_fn);
}

bool ray_face_intersection_quad(const float3 &ray_start,
                                const IsectRayPrecalc *isect_precalc,
                                const float3 &t0,
                                const float3 &t1,
                                const float3 &t2,
                                const float3 &t3,
                                float *depth)
{
  float depth_test;

  if ((isect_ray_tri_watertight_v3(ray_start, isect_precalc, t0, t1, t2, &depth_test, nullptr) &&
       (depth_test < *depth)) ||
      (isect_ray_tri_watertight_v3(ray_start, isect_precalc, t0, t2, t3, &depth_test, nullptr) &&
       (depth_test < *depth)))
  {
    *depth = depth_test;
    return true;
  }

  return false;
}

bool ray_face_intersection_tri(const float3 &ray_start,
                               const IsectRayPrecalc *isect_precalc,
                               const float3 &t0,
                               const float3 &t1,
                               const float3 &t2,
                               float *depth)
{
  float depth_test;
  if (isect_ray_tri_watertight_v3(ray_start, isect_precalc, t0, t1, t2, &depth_test, nullptr) &&
      (depth_test < *depth))
  {
    *depth = depth_test;
    return true;
  }

  return false;
}

/* Take advantage of the fact we know this won't be an intersection.
 * Just handle ray-tri edges. */
static float dist_squared_ray_to_tri_v3_fast(const float3 &ray_origin,
                                             const float3 &ray_direction,
                                             const float3 &v0,
                                             const float3 &v1,
                                             const float3 &v2,
                                             float3 &r_point,
                                             float *r_depth)
{
  const float *tri[3] = {v0, v1, v2};
  float dist_sq_best = FLT_MAX;
  for (int i = 0, j = 2; i < 3; j = i++) {
    float3 point_test;
    float depth_test = FLT_MAX;
    const float dist_sq_test = dist_squared_ray_to_seg_v3(
        ray_origin, ray_direction, tri[i], tri[j], point_test, &depth_test);
    if (dist_sq_test < dist_sq_best || i == 0) {
      copy_v3_v3(r_point, point_test);
      *r_depth = depth_test;
      dist_sq_best = dist_sq_test;
    }
  }
  return dist_sq_best;
}

bool ray_face_nearest_quad(const float3 &ray_start,
                           const float3 &ray_normal,
                           const float3 &t0,
                           const float3 &t1,
                           const float3 &t2,
                           const float3 &t3,
                           float *r_depth,
                           float *dist_sq)
{
  float dist_sq_test;
  float3 co;
  float depth_test;

  if ((dist_sq_test = dist_squared_ray_to_tri_v3_fast(
           ray_start, ray_normal, t0, t1, t2, co, &depth_test)) < *dist_sq)
  {
    *dist_sq = dist_sq_test;
    *r_depth = depth_test;
    if ((dist_sq_test = dist_squared_ray_to_tri_v3_fast(
             ray_start, ray_normal, t0, t2, t3, co, &depth_test)) < *dist_sq)
    {
      *dist_sq = dist_sq_test;
      *r_depth = depth_test;
    }
    return true;
  }

  return false;
}

bool ray_face_nearest_tri(const float3 &ray_start,
                          const float3 &ray_normal,
                          const float3 &t0,
                          const float3 &t1,
                          const float3 &t2,
                          float *r_depth,
                          float *dist_sq)
{
  float dist_sq_test;
  float3 co;
  float depth_test;

  if ((dist_sq_test = dist_squared_ray_to_tri_v3_fast(
           ray_start, ray_normal, t0, t1, t2, co, &depth_test)) < *dist_sq)
  {
    *dist_sq = dist_sq_test;
    *r_depth = depth_test;
    return true;
  }

  return false;
}

static void calc_mesh_intersect_data(const Span<int> corner_verts,
                                     const Span<int3> corner_tris,
                                     const float3 &ray_start,
                                     const float3 &ray_normal,
                                     const int face_index,
                                     const int tri_index,
                                     const std::array<const float *, 3> co,
                                     const float depth,
                                     int &r_active_vertex,
                                     int &r_active_face_index,
                                     float3 &r_face_normal)

{
  float3 nearest_vertex_co(0.0f);
  normal_tri_v3(r_face_normal, co[0], co[1], co[2]);

  const float3 location = ray_start + ray_normal * depth;
  for (int i = 0; i < co.size(); i++) {
    /* Always assign nearest_vertex_co in the first iteration to avoid comparison against
     * uninitialized values. This stores the closest vertex in the current intersecting
     * triangle. */
    if (i == 0 ||
        len_squared_v3v3(location, co[i]) < len_squared_v3v3(location, nearest_vertex_co))
    {
      nearest_vertex_co = co[i];
      r_active_vertex = corner_verts[corner_tris[tri_index][i]];
      r_active_face_index = face_index;
    }
  }
}

bool node_raycast_mesh(const MeshNode &node,
                       const Span<float3> node_positions,
                       const Span<float3> vert_positions,
                       const OffsetIndices<int> faces,
                       const Span<int> corner_verts,
                       const Span<int3> corner_tris,
                       const Span<bool> hide_poly,
                       const float3 &ray_start,
                       const float3 &ray_normal,
                       IsectRayPrecalc *isect_precalc,
                       float *depth,
                       int &r_active_vertex,
                       int &r_active_face_index,
                       float3 &r_face_normal)
{
  const Span<int> face_indices = node.faces();

  bool hit = false;
  if (node_positions.is_empty()) {
    for (const int i : face_indices.index_range()) {
      const int face_i = face_indices[i];
      if (!hide_poly.is_empty() && hide_poly[face_i]) {
        continue;
      }

      for (const int tri_i : bke::mesh::face_triangles_range(faces, face_i)) {
        const int3 &tri = corner_tris[tri_i];
        const std::array<const float *, 3> co{{vert_positions[corner_verts[tri[0]]],
                                               vert_positions[corner_verts[tri[1]]],
                                               vert_positions[corner_verts[tri[2]]]}};
        if (ray_face_intersection_tri(ray_start, isect_precalc, co[0], co[1], co[2], depth)) {
          hit = true;
          calc_mesh_intersect_data(corner_verts,
                                   corner_tris,
                                   ray_start,
                                   ray_normal,
                                   face_i,
                                   tri_i,
                                   co,
                                   *depth,
                                   r_active_vertex,
                                   r_active_face_index,
                                   r_face_normal);
        }
      }
    }
  }
  else {
    const MeshNode::LocalVertMap &vert_map = node.vert_indices_;
    for (const int i : face_indices.index_range()) {
      const int face_i = face_indices[i];
      if (!hide_poly.is_empty() && hide_poly[face_i]) {
        continue;
      }

      for (const int tri_i : bke::mesh::face_triangles_range(faces, face_i)) {
        const int3 &tri = corner_tris[tri_i];
        const std::array<const float *, 3> co{
            {node_positions[vert_map.index_of(corner_verts[tri[0]])],
             node_positions[vert_map.index_of(corner_verts[tri[1]])],
             node_positions[vert_map.index_of(corner_verts[tri[2]])]}};
        if (ray_face_intersection_tri(ray_start, isect_precalc, co[0], co[1], co[2], depth)) {
          hit = true;
          calc_mesh_intersect_data(corner_verts,
                                   corner_tris,
                                   ray_start,
                                   ray_normal,
                                   face_i,
                                   tri_i,
                                   co,
                                   *depth,
                                   r_active_vertex,
                                   r_active_face_index,
                                   r_face_normal);
        }
      }
    }
  }

  return hit;
}

static void calc_grids_intersect_data(const float3 &ray_start,
                                      const float3 &ray_normal,
                                      const int grid,
                                      const short x,
                                      const short y,
                                      const std::array<const float *, 4> co,
                                      const float depth,
                                      SubdivCCGCoord &r_active_vertex,
                                      int &r_active_grid_index,
                                      float3 &r_face_normal)

{
  float3 nearest_vertex_co;
  normal_quad_v3(r_face_normal, co[0], co[1], co[2], co[3]);

  const float3 location = ray_start + ray_normal * depth;

  constexpr short x_it[4] = {0, 1, 1, 0};
  constexpr short y_it[4] = {1, 1, 0, 0};

  for (int i = 0; i < co.size(); i++) {
    /* Always assign nearest_vertex_co in the first iteration to avoid comparison against
     * uninitialized values. This stores the closest vertex in the current intersecting
     * quad. */
    if (i == 0 ||
        len_squared_v3v3(location, co[i]) < len_squared_v3v3(location, nearest_vertex_co))
    {
      copy_v3_v3(nearest_vertex_co, co[i]);
      r_active_vertex = SubdivCCGCoord{grid, short(x + x_it[i]), short(y + y_it[i])};
    }
  }
  r_active_grid_index = grid;
}

/** Quads per side of a tile: a grid's quads are tested a tile at a time, a tile's bounds first. */
static constexpr int RAYCAST_TILE = GRID_TILE;

/** The ray (start + normal * t) meets the box (slightly grown) at some t in [0, max_depth). */
static bool ray_hits_box(const float3 &ray_start,
                         const float3 &inv_normal,
                         float3 lo,
                         float3 hi,
                         const float max_depth)
{
  /* Grown a little: the watertight test counts hits on a quad's very edges. */
  const float3 pad = (hi - lo) * 1e-4f + float3(1e-6f);
  lo -= pad;
  hi += pad;
  float t_near = 0.0f, t_far = max_depth;
  for (int i = 0; i < 3; i++) {
    float t0 = (lo[i] - ray_start[i]) * inv_normal[i];
    float t1 = (hi[i] - ray_start[i]) * inv_normal[i];
    if (std::isnan(t0) || std::isnan(t1)) {
      /* Parallel to this slab, starting inside it (0 * inf). */
      if (ray_start[i] < lo[i] || ray_start[i] > hi[i]) {
        return false;
      }
      continue;
    }
    if (t0 > t1) {
      std::swap(t0, t1);
    }
    t_near = std::max(t_near, t0);
    t_far = std::min(t_far, t1);
    if (t_near > t_far) {
      return false;
    }
  }
  return true;
}

bool node_raycast_grids(const SubdivCCG &subdiv_ccg,
                        GridsNode &node,
                        const Span<float3> node_positions,
                        const float3 &ray_start,
                        const float3 &ray_normal,
                        const IsectRayPrecalc *isect_precalc,
                        float *depth,
                        SubdivCCGCoord &r_active_vertex,
                        int &r_active_grid_index,
                        float3 &r_face_normal,
                        const Span<Bounds<float3>> node_tile_bounds)
{
  /* Each grid is split in tiles of quads: a tile whose bounds the ray misses (or meets beyond the
   * nearest hit so far) is skipped, and the tiles are tested in parallel. A multires grid can't
   * be split into smaller tree nodes, so at high levels (263,000 quads a grid at level 10) a ray
   * would otherwise test every quad of every node it reaches: the brush cursor does this on
   * every redraw. The result is the same nearest hit as testing every quad. */
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<int> grids = node.grids();
  const int grid_size = key.grid_size;
  const int quads = grid_size - 1;
  const int tiles = (quads + RAYCAST_TILE - 1) / RAYCAST_TILE;
  const BitGroupVector<> &grid_hidden = subdiv_ccg.grid_hidden;
  const Span<float3> positions = subdiv_ccg.positions;
  const bool use_node_positions = !node_positions.is_empty();

  /* A grid's corner position (index `i` in the node, its grid number `grid`). */
  auto position = [&](const int i, const int grid, const int x, const int y) -> const float * {
    if (use_node_positions) {
      return node_positions[i * key.grid_area + y * grid_size + x];
    }
    return positions[grid * key.grid_area + CCG_grid_xy_to_index(grid_size, x, y)];
  };

  float3 inv_normal;
  for (int i = 0; i < 3; i++) {
    inv_normal[i] = 1.0f / ray_normal[i]; /* +-inf on a zero component: handled by the test. */
  }

  struct Hit {
    float depth;
    int i = -1;
    short x = 0, y = 0;
  };
  const float start_depth = *depth;
  const int64_t tile_count = int64_t(grids.size()) * tiles * tiles;
  /* The tile bounds kept on the node (current positions, not the original ones): made by the
   * first ray to reach the node since its positions changed, then used by every ray after. */
  if (!use_node_positions && node.tile_bounds_.size() != tile_count) {
    node.tile_bounds_.reinitialize(tile_count);
    MutableSpan<Bounds<float3>> tile_bounds = node.tile_bounds_;
    threading::parallel_for(IndexRange(tile_count), 64, [&](const IndexRange range) {
      for (const int64_t t : range) {
        const int i = int(t / (int64_t(tiles) * tiles));
        const int tile = int(t % (int64_t(tiles) * tiles));
        tile_bounds[t] = tile_bounds_calc(
            positions.slice(bke::ccg::grid_range(key.grid_area, grids[i])), grid_size, tiles, tile);
      }
    });
    tile_bounds_written(node);
  }
  /* With `node_positions` (a stroke's original positions), the caller's tile bounds of those
   * (`node_tile_bounds`, same layout) when it has them; otherwise each tile's from its vertices. */
  const Span<Bounds<float3>> cached = use_node_positions ? node_tile_bounds :
                                                           node.tile_bounds_.as_span();
  const bool cached_tiles = cached.size() == tile_count;
  const Hit best = threading::parallel_reduce(
      IndexRange(tile_count),
      64,
      Hit{start_depth},
      [&](const IndexRange range, Hit hit) {
        for (const int64_t t : range) {
          const int i = int(t / (int64_t(tiles) * tiles));
          const int tile = int(t % (int64_t(tiles) * tiles));
          const int grid = grids[i];
          const int x0 = (tile % tiles) * RAYCAST_TILE, y0 = (tile / tiles) * RAYCAST_TILE;
          const int x1 = std::min(x0 + RAYCAST_TILE, quads), y1 = std::min(y0 + RAYCAST_TILE, quads);
          float3 lo, hi;
          if (cached_tiles) {
            /* Kept with the node's bounds (current positions), or the caller's. */
            lo = cached[t].min;
            hi = cached[t].max;
          }
          else {
            lo = float3(FLT_MAX);
            hi = float3(-FLT_MAX);
            for (int y = y0; y <= y1; y++) {
              for (int x = x0; x <= x1; x++) {
                math::min_max(float3(position(i, grid, x, y)), lo, hi);
              }
            }
          }
          if (!ray_hits_box(ray_start, inv_normal, lo, hi, hit.depth)) {
            continue;
          }
          for (int y = y0; y < y1; y++) {
            for (int x = x0; x < x1; x++) {
              if (!grid_hidden.is_empty() &&
                  BKE_paint_is_grid_face_hidden(grid_hidden[grid], grid_size, x, y))
              {
                continue;
              }
              float d = hit.depth;
              if (ray_face_intersection_quad(ray_start,
                                             isect_precalc,
                                             position(i, grid, x, y + 1),
                                             position(i, grid, x + 1, y + 1),
                                             position(i, grid, x + 1, y),
                                             position(i, grid, x, y),
                                             &d))
              {
                hit = Hit{d, i, short(x), short(y)};
              }
            }
          }
        }
        return hit;
      },
      [](const Hit &a, const Hit &b) {
        /* The nearest; on a tie the first in the order the full search would meet them. */
        if (a.i < 0) {
          return b;
        }
        if (b.i < 0) {
          return a;
        }
        if (a.depth != b.depth) {
          return a.depth < b.depth ? a : b;
        }
        return (a.i < b.i || (a.i == b.i && (a.y < b.y || (a.y == b.y && a.x < b.x)))) ? a : b;
      });

  if (best.i < 0) {
    return false;
  }
  *depth = best.depth;
  const int grid = grids[best.i];
  const std::array<const float *, 4> co{{position(best.i, grid, best.x, best.y + 1),
                                         position(best.i, grid, best.x + 1, best.y + 1),
                                         position(best.i, grid, best.x + 1, best.y),
                                         position(best.i, grid, best.x, best.y)}};
  calc_grids_intersect_data(ray_start,
                            ray_normal,
                            grid,
                            best.x,
                            best.y,
                            co,
                            best.depth,
                            r_active_vertex,
                            r_active_grid_index,
                            r_face_normal);
  return true;
}

void clip_ray_ortho(
    Tree &pbvh, bool original, float ray_start[3], float ray_end[3], float ray_normal[3])
{
  if (tree_is_empty(pbvh)) {
    return;
  }
  float rootmin_start, rootmin_end;
  Bounds<float3> bb_root;
  float bb_center[3], bb_diff[3];
  IsectRayAABB_Precalc ray;
  float ray_normal_inv[3];
  float offset = 1.0f + 1e-3f;
  const float offset_vec[3] = {1e-3f, 1e-3f, 1e-3f};

  if (original) {
    bb_root = first_node(pbvh).bounds_orig();
  }
  else {
    bb_root = first_node(pbvh).bounds();
  }

  /* Calc rough clipping to avoid overflow later. See #109555. */
  float mat[3][3];
  axis_dominant_v3_to_m3(mat, ray_normal);
  float a[3], b[3], min[3] = {FLT_MAX, FLT_MAX, FLT_MAX}, max[3] = {FLT_MIN, FLT_MIN, FLT_MIN};

  /* Compute AABB bounds rotated along ray_normal. */
  copy_v3_v3(a, bb_root.min);
  copy_v3_v3(b, bb_root.max);
  mul_m3_v3(mat, a);
  mul_m3_v3(mat, b);
  minmax_v3v3_v3(min, max, a);
  minmax_v3v3_v3(min, max, b);

  float cent[3];

  /* Find midpoint of aabb on ray. */
  mid_v3_v3v3(cent, bb_root.min, bb_root.max);
  float t = line_point_factor_v3(cent, ray_start, ray_end);
  interp_v3_v3v3(cent, ray_start, ray_end, t);

  /* Compute rough interval. */
  float dist = max[2] - min[2];
  madd_v3_v3v3fl(ray_start, cent, ray_normal, -dist);
  madd_v3_v3v3fl(ray_end, cent, ray_normal, dist);

  /* Slightly offset min and max in case we have a zero width node
   * (due to a plane mesh for instance), or faces very close to the bounding box boundary. */
  mid_v3_v3v3(bb_center, bb_root.max, bb_root.min);
  /* Diff should be same for both min/max since it's calculated from center. */
  sub_v3_v3v3(bb_diff, bb_root.max, bb_center);
  /* Handles case of zero width bb. */
  add_v3_v3(bb_diff, offset_vec);
  madd_v3_v3v3fl(bb_root.max, bb_center, bb_diff, offset);
  madd_v3_v3v3fl(bb_root.min, bb_center, bb_diff, -offset);

  /* Final projection of start ray. */
  isect_ray_aabb_v3_precalc(&ray, ray_start, ray_normal);
  if (!isect_ray_aabb_v3(&ray, bb_root.min, bb_root.max, &rootmin_start)) {
    return;
  }

  /* Final projection of end ray. */
  mul_v3_v3fl(ray_normal_inv, ray_normal, -1.0);
  isect_ray_aabb_v3_precalc(&ray, ray_end, ray_normal_inv);
  /* Unlikely to fail exiting if entering succeeded, still keep this here. */
  if (!isect_ray_aabb_v3(&ray, bb_root.min, bb_root.max, &rootmin_end)) {
    return;
  }

  /*
   * As a last-ditch effort to correct floating point overflow compute
   * and add an epsilon if rootmin_start == rootmin_end.
   */

  float epsilon = (std::nextafter(rootmin_start, rootmin_start + 1000.0f) - rootmin_start) *
                  5000.0f;

  if (rootmin_start == rootmin_end) {
    rootmin_start -= epsilon;
    rootmin_end += epsilon;
  }

  madd_v3_v3v3fl(ray_start, ray_start, ray_normal, rootmin_start);
  madd_v3_v3v3fl(ray_end, ray_end, ray_normal_inv, rootmin_end);
}

/* -------------------------------------------------------------------- */

static std::optional<float> nearest_to_ray_aabb_dist_sq(
    const Node &node, const DistRayAABB_Precalc &dist_ray_to_aabb_precalc, const bool original)
{
  const Bounds<float3> &bounds = original ? node.bounds_orig_ : node.bounds_;

  float co_dummy[3], depth;
  const float distance = dist_squared_ray_to_aabb_v3(
      &dist_ray_to_aabb_precalc, bounds.min, bounds.max, co_dummy, &depth);
  /* Ideally we would skip distances outside the range. */
  if (depth <= 0.0f) {
    return std::nullopt;
  }
  return distance;
}

void find_nearest_to_ray(Tree &pbvh,
                         const FunctionRef<void(Node &node, float *distance)> fn,
                         const float3 &ray_start,
                         const float3 &ray_normal,
                         const bool original)
{
  if (!original) {
    gpu_work_wait();
  }
  else {
    gpu_ray_wait(pbvh, ray_start, ray_normal, true);
  }
  const DistRayAABB_Precalc ray_dist_precalc = dist_squared_ray_to_aabb_v3_precalc(ray_start,
                                                                                   ray_normal);

  search_callback_occluded(
      pbvh,
      [&](const Node &node) {
        return nearest_to_ray_aabb_dist_sq(node, ray_dist_precalc, original);
      },
      fn);
}

static bool pbvh_faces_node_nearest_to_ray(const MeshNode &node,
                                           const Span<float3> node_positions,
                                           const Span<float3> vert_positions,
                                           const OffsetIndices<int> faces,
                                           const Span<int> corner_verts,
                                           const Span<int3> corner_tris,
                                           const Span<bool> hide_poly,
                                           const float3 &ray_start,
                                           const float3 &ray_normal,
                                           float *r_depth,
                                           float *dist_sq)
{
  const Span<int> face_indices = node.faces();

  bool hit = false;
  if (node_positions.is_empty()) {
    for (const int i : face_indices.index_range()) {
      const int face_i = face_indices[i];
      if (!hide_poly.is_empty() && hide_poly[face_i]) {
        continue;
      }

      for (const int tri_i : bke::mesh::face_triangles_range(faces, face_i)) {
        const int3 &corner_tri = corner_tris[tri_i];
        hit |= ray_face_nearest_tri(ray_start,
                                    ray_normal,
                                    vert_positions[corner_verts[corner_tri[0]]],
                                    vert_positions[corner_verts[corner_tri[1]]],
                                    vert_positions[corner_verts[corner_tri[2]]],
                                    r_depth,
                                    dist_sq);
      }
    }
  }
  else {
    const MeshNode::LocalVertMap &vert_map = node.vert_indices_;
    for (const int i : face_indices.index_range()) {
      const int face_i = face_indices[i];
      if (!hide_poly.is_empty() && hide_poly[face_i]) {
        continue;
      }

      for (const int tri_i : bke::mesh::face_triangles_range(faces, face_i)) {
        const int3 &corner_tri = corner_tris[tri_i];
        hit |= ray_face_nearest_tri(ray_start,
                                    ray_normal,
                                    node_positions[vert_map.index_of(corner_verts[corner_tri[0]])],
                                    node_positions[vert_map.index_of(corner_verts[corner_tri[1]])],
                                    node_positions[vert_map.index_of(corner_verts[corner_tri[2]])],
                                    r_depth,
                                    dist_sq);
      }
    }
  }

  return hit;
}

static bool pbvh_grids_node_nearest_to_ray(const SubdivCCG &subdiv_ccg,
                                           GridsNode &node,
                                           const Span<float3> node_positions,
                                           const float ray_start[3],
                                           const float ray_normal[3],
                                           float *r_depth,
                                           float *dist_sq)
{
  const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
  const Span<int> grids = node.grids();
  const int grid_size = key.grid_size;
  const BitGroupVector<> &grid_hidden = subdiv_ccg.grid_hidden;
  const Span<float3> positions = subdiv_ccg.positions;

  bool hit = false;
  if (node_positions.is_empty()) {
    for (const int grid : grids) {
      const Span<float3> grid_positions = positions.slice(bke::ccg::grid_range(key, grid));
      for (const short y : IndexRange(grid_size - 1)) {
        for (const short x : IndexRange(grid_size - 1)) {
          if (!grid_hidden.is_empty()) {
            if (BKE_paint_is_grid_face_hidden(grid_hidden[grid], grid_size, x, y)) {
              continue;
            }
          }
          hit |= ray_face_nearest_quad(
              ray_start,
              ray_normal,
              grid_positions[CCG_grid_xy_to_index(grid_size, x, y)],
              grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y)],
              grid_positions[CCG_grid_xy_to_index(grid_size, x + 1, y + 1)],
              grid_positions[CCG_grid_xy_to_index(grid_size, x, y + 1)],
              r_depth,
              dist_sq);
        }
      }
    }
  }
  else {
    for (const int i : grids.index_range()) {
      const int grid = grids[i];
      const Span<float3> grid_positions = node_positions.slice(bke::ccg::grid_range(key, i));
      for (const short y : IndexRange(grid_size - 1)) {
        for (const short x : IndexRange(grid_size - 1)) {
          if (!grid_hidden.is_empty()) {
            if (BKE_paint_is_grid_face_hidden(grid_hidden[grid], grid_size, x, y)) {
              continue;
            }
          }
          hit |= ray_face_nearest_quad(ray_start,
                                       ray_normal,
                                       grid_positions[y * grid_size + x],
                                       grid_positions[y * grid_size + x + 1],
                                       grid_positions[(y + 1) * grid_size + x + 1],
                                       grid_positions[(y + 1) * grid_size + x],
                                       r_depth,
                                       dist_sq);
        }
      }
    }
  }

  return hit;
}

bool find_nearest_to_ray_node(Tree &pbvh,
                              Node &node,
                              const Span<float3> node_positions,
                              bool use_origco,
                              const Span<float3> vert_positions,
                              const OffsetIndices<int> faces,
                              const Span<int> corner_verts,
                              const Span<int3> corner_tris,
                              const Span<bool> hide_poly,
                              const SubdivCCG *subdiv_ccg,
                              const float ray_start[3],
                              const float ray_normal[3],
                              float *depth,
                              float *dist_sq)
{
  if (node.flag_ & Node::FullyHidden) {
    return false;
  }
  switch (pbvh.type()) {
    case Type::Mesh:
      return pbvh_faces_node_nearest_to_ray(static_cast<MeshNode &>(node),
                                            node_positions,
                                            vert_positions,
                                            faces,
                                            corner_verts,
                                            corner_tris,
                                            hide_poly,
                                            ray_start,
                                            ray_normal,
                                            depth,
                                            dist_sq);
    case Type::Grids:
      return pbvh_grids_node_nearest_to_ray(*subdiv_ccg,
                                            static_cast<GridsNode &>(node),
                                            node_positions,
                                            ray_start,
                                            ray_normal,
                                            depth,
                                            dist_sq);
    case Type::BMesh:
      return bmesh_node_nearest_to_ray(
          static_cast<BMeshNode &>(node), ray_start, ray_normal, depth, dist_sq, use_origco);
  }
  BLI_assert_unreachable();
  return false;
}

enum class PlaneAABBIsect : int8_t {
  Inside,
  Outside,
  Intersect,
};

/* Adapted from:
 * http://www.gamedev.net/community/forums/topic.asp?topic_id=512123
 * Returns true if the AABB is at least partially within the frustum
 * (ok, not a real frustum), false otherwise.
 */
static PlaneAABBIsect test_frustum_aabb(const Bounds<float3> &bounds,
                                        const Span<float4> frustum_planes)
{
  PlaneAABBIsect ret = PlaneAABBIsect::Inside;

  for (const int i : frustum_planes.index_range()) {
    float vmin[3], vmax[3];

    for (int axis = 0; axis < 3; axis++) {
      if (frustum_planes[i][axis] < 0) {
        vmin[axis] = bounds.min[axis];
        vmax[axis] = bounds.max[axis];
      }
      else {
        vmin[axis] = bounds.max[axis];
        vmax[axis] = bounds.min[axis];
      }
    }

    if (dot_v3v3(frustum_planes[i], vmin) + frustum_planes[i][3] < 0) {
      return PlaneAABBIsect::Outside;
    }
    if (dot_v3v3(frustum_planes[i], vmax) + frustum_planes[i][3] <= 0) {
      ret = PlaneAABBIsect::Intersect;
    }
  }

  return ret;
}

bool node_frustum_contain_aabb(const Node &node, const Span<float4> frustum_planes)
{
  return test_frustum_aabb(node.bounds_, frustum_planes) != PlaneAABBIsect::Outside;
}

bool node_frustum_exclude_aabb(const Node &node, const Span<float4> frustum_planes)
{
  return test_frustum_aabb(node.bounds_, frustum_planes) != PlaneAABBIsect::Inside;
}

}  // namespace bke::pbvh

void BKE_pbvh_vert_coords_apply(bke::pbvh::Tree &pbvh, const Span<float3> vert_positions)
{
  using namespace blender::bke::pbvh;
  pbvh.tag_positions_changed(IndexRange(pbvh.nodes_num()));
  pbvh.update_bounds_mesh(vert_positions);
  store_bounds_orig(pbvh);
}

int BKE_pbvh_debug_draw_gen_get(bke::pbvh::Node &node)
{
  return node.debug_draw_gen_;
}

void BKE_pbvh_sync_visibility_from_verts(Object &object)
{
  using namespace blender::bke;
  const SculptSession &ss = *object.runtime->sculpt_session;
  switch (object::pbvh_get(object)->type()) {
    case bke::pbvh::Type::Mesh: {
      Mesh &mesh = *id_cast<Mesh *>(object.data);
      mesh_hide_vert_flush(mesh);
      break;
    }
    case bke::pbvh::Type::BMesh: {
      BMesh &bm = *ss.bm;
      BMIter iter;
      BMVert *v;
      BMEdge *e;
      BMFace *f;

      BM_ITER_MESH (f, &iter, &bm, BM_FACES_OF_MESH) {
        BM_elem_flag_disable(f, BM_ELEM_HIDDEN);
      }

      BM_ITER_MESH (e, &iter, &bm, BM_EDGES_OF_MESH) {
        BM_elem_flag_disable(e, BM_ELEM_HIDDEN);
      }

      BM_ITER_MESH (v, &iter, &bm, BM_VERTS_OF_MESH) {
        if (!BM_elem_flag_test(v, BM_ELEM_HIDDEN)) {
          continue;
        }
        BMIter iter_l;
        BMLoop *l;

        BM_ITER_ELEM (l, &iter_l, v, BM_LOOPS_OF_VERT) {
          BM_elem_flag_enable(l->e, BM_ELEM_HIDDEN);
          BM_elem_flag_enable(l->f, BM_ELEM_HIDDEN);
        }
      }
      break;
    }
    case bke::pbvh::Type::Grids: {
      Mesh &mesh = *id_cast<Mesh *>(object.data);
      const SubdivCCG &subdiv_ccg = *ss.subdiv_ccg;
      const BitGroupVector<> &grid_hidden = subdiv_ccg.grid_hidden;
      const CCGKey key = BKE_subdiv_ccg_key_top_level(subdiv_ccg);
      const OffsetIndices faces = mesh.faces();

      IndexMaskMemory memory;
      const IndexMask hidden_faces =
          !grid_hidden.is_empty() ?
              IndexMask::from_predicate(
                  faces.index_range(),
                  memory,
                  [&](const int i) {
                    const IndexRange face = faces[i];
                    return std::any_of(face.begin(), face.end(), [&](const int corner) {
                      return grid_hidden[corner][key.grid_area - 1];
                    });
                  },
                  exec_mode::grain_size(1024)) :
              IndexMask();

      MutableAttributeAccessor attributes = mesh.attributes_for_write();
      if (hidden_faces.is_empty()) {
        attributes.remove(".hide_poly");
      }
      else {
        SpanAttributeWriter<bool> hide_poly = attributes.lookup_or_add_for_write_span<bool>(
            ".hide_poly", AttrDomain::Face, AttributeInitConstruct());
        hide_poly.span.fill(false);
        index_mask::masked_fill(hide_poly.span, true, hidden_faces);
        hide_poly.finish();
      }

      mesh_hide_face_flush(mesh);
      break;
    }
  }
}

namespace bke::pbvh {

IndexMask all_leaf_nodes(const Tree &pbvh, IndexMaskMemory &memory)
{
  return std::visit(
      [&](const auto &nodes) {
        return IndexMask::from_predicate(nodes.index_range(), memory, [&](const int i) {
          return (nodes[i].flag_ & Node::Leaf) != 0;
        });
      },
      pbvh.nodes_);
}

static Vector<Node *> search_gather(Tree &pbvh,
                                    const FunctionRef<bool(Node &)> scb,
                                    Node::Flags leaf_flag)
{
  if (tree_is_empty(pbvh)) {
    return {};
  }

  PBVHIter iter;
  Vector<Node *> nodes;

  pbvh_iter_begin(&iter, pbvh, scb);

  Node *node;
  while ((node = pbvh_iter_next(&iter, leaf_flag))) {
    if (node->flag_ & leaf_flag) {
      nodes.append(node);
    }
  }

  return nodes;
}

IndexMask search_nodes(const Tree &pbvh,
                       IndexMaskMemory &memory,
                       FunctionRef<bool(const Node &)> filter_fn)
{
  Vector<Node *> nodes = search_gather(
      const_cast<Tree &>(pbvh), [&](Node &node) { return filter_fn(node); }, Node::Leaf);
  Array<int> indices(nodes.size());
  std::visit(
      [&](const auto &pbvh_nodes) {
        using VectorT = std::decay_t<decltype(pbvh_nodes)>;
        for (const int i : nodes.index_range()) {
          indices[i] = static_cast<typename VectorT::value_type *>(nodes[i]) - pbvh_nodes.data();
        }
      },
      pbvh.nodes_);
  std::ranges::sort(indices);
  return IndexMask::from_indices(indices.as_span(), memory);
}

}  // namespace bke::pbvh
}  // namespace blender

namespace blender::bke::sculpt_timing {

Totals g_totals;

void report_if_requested()
{
  if (G.debug_value != SCULPT_TIMING_REPORT) {
    return;
  }
  G.debug_value = SCULPT_TIMING_ON;
  char documents[FILE_MAX];
  if (BKE_appdir_folder_documents(documents)) {
    char path[FILE_MAX];
    BLI_path_join(path, sizeof(path), documents, "sculpt_timing.log");
    if (FILE *file = BLI_fopen(path, "a")) {
      fprintf(file,
              "brush_ms=%.3f undo_ms=%.3f normals_ms=%.3f bounds_ms=%.3f draw_upload_ms=%.3f "
              "gpu_select_ms=%.3f gpu_kernel_ms=%.3f gpu_bounds_ms=%.3f area_ms=%.3f "
              "dabs=%lld nodes=%lld gpu_dabs=%lld n_gpu_ms=%.3f n_tiles_ms=%.3f "
              "n_stitch_ms=%.3f n_full_ms=%.3f n_calls=%lld gpu_exec_ms=%.3f gpu_calls=%lld "
              "gpu_wait_ms=%.3f gpu_start_lat_ms=%.3f gpu_end_lat_ms=%.3f node_search_ms=%.3f "
              "raycast_ms=%.3f area_setup_ms=%.3f gpu_gap_ms=%.3f gpu_gaps=%lld gpu_queued=%lld gpu_rays=%lld gpu_bounds_synced=%lld "
              "area_exec_ms=%.3f area_wait_ms=%.3f area_reduce_ms=%.3f gpu_filters=%lld "
              "direct_waits=%lld direct_wait_ms=%.3f\n",
              g_totals.seconds[Brush] * 1000.0,
              g_totals.seconds[Undo] * 1000.0,
              g_totals.seconds[Normals] * 1000.0,
              g_totals.seconds[Bounds] * 1000.0,
              g_totals.seconds[DrawUpload] * 1000.0,
              g_totals.seconds[GpuSelect] * 1000.0,
              g_totals.seconds[GpuKernel] * 1000.0,
              g_totals.seconds[GpuBounds] * 1000.0,
              g_totals.seconds[AreaNormalCenter] * 1000.0,
              (long long)g_totals.dabs,
              (long long)g_totals.nodes,
              (long long)g_totals.gpu_dabs,
              g_totals.seconds[NormalsGpu] * 1000.0,
              g_totals.seconds[NormalsTiles] * 1000.0,
              g_totals.seconds[NormalsStitch] * 1000.0,
              g_totals.seconds[NormalsFull] * 1000.0,
              (long long)g_totals.normal_updates,
              g_totals.gpu_exec_seconds * 1000.0,
              (long long)g_totals.gpu_calls,
              g_totals.gpu_wait_seconds * 1000.0,
              g_totals.gpu_start_latency_seconds * 1000.0,
              g_totals.gpu_end_latency_seconds * 1000.0,
              g_totals.seconds[NodeSearch] * 1000.0,
              g_totals.seconds[Raycast] * 1000.0,
              g_totals.seconds[AreaSetup] * 1000.0,
              g_totals.gpu_gap_seconds * 1000.0,
              (long long)g_totals.gpu_gaps,
              (long long)g_totals.gpu_queued,
              (long long)g_totals.gpu_rays,
              (long long)g_totals.gpu_bounds_synced,
              g_totals.area_exec_seconds * 1000.0,
              g_totals.area_wait_seconds * 1000.0,
              g_totals.area_reduce_seconds * 1000.0,
              (long long)g_totals.gpu_filter_steps,
              (long long)g_totals.direct_waits,
              g_totals.direct_wait_seconds * 1000.0);
      fclose(file);
    }
  }
  g_totals = {};
}

}  // namespace blender::bke::sculpt_timing


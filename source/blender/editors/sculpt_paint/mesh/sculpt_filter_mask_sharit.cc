/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT (plan step F6, dense mask filters): Mask Filter Smooth, Sharpen, Grow and Shrink on
 * dense meshes, as `sculpt_filter_mask.cc` does them, but with each node's vertex neighbors found
 * once per filter run instead of once per iteration (they only depend on the topology and the
 * hidden faces, which the filter doesn't change). The per-vertex math, its order and the undo
 * pushes are the stock ones, so the result is the same bit for bit. Off switch
 * `mask_filter_cache_off_`.
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include "BLI_array.hh"
#include "BLI_enumerable_thread_specific.hh"
#include "BLI_index_mask.hh"
#include "BLI_offset_indices.hh"
#include "BLI_task.hh"

#include "BKE_attribute.hh"
#include "BKE_mesh.hh"
#include "BKE_paint_bvh.hh"

#include "DNA_mesh_types.h"
#include "DNA_object_types.h"

#include "mesh_brush_common.hh"
#include "paint_mask.hh"
#include "sculpt_filter_mask_sharit.hh"
#include "sculpt_intern.hh"
#include "sculpt_smooth.hh"
#include "sculpt_undo.hh"

#include "BLI_sharit_dev_switch.hh"

namespace blender::ed::sculpt_paint::mask::sharit {

namespace {

/** Each node's (unique) vertices' neighbors, in node mask order, as #calc_vert_neighbors gives
 * them. */
struct NodeNeighbors {
  Array<Vector<int>> offsets;
  Array<Vector<int>> data;
  GroupedSpan<int> get(const int pos) const
  {
    return GroupedSpan<int>(OffsetIndices<int>(offsets[pos]), data[pos]);
  }
};

/* The same as `sculpt_filter_mask.cc`'s. */
void copy_old_hidden_mask_mesh(const Span<int> verts,
                               const Span<bool> hide_vert,
                               const Span<float> mask,
                               const MutableSpan<float> new_mask)
{
  if (hide_vert.is_empty()) {
    return;
  }
  for (const int i : verts.index_range()) {
    if (hide_vert[verts[i]]) {
      new_mask[i] = mask[verts[i]];
    }
  }
}

/* The same as `sculpt_filter_mask.cc`'s. */
void sharpen_masks(const Span<float> old_masks, const MutableSpan<float> new_mask)
{
  for (const int i : old_masks.index_range()) {
    float val = new_mask[i];
    float mask = old_masks[i];
    val -= mask;
    if (mask > 0.5f) {
      mask += 0.05f;
    }
    else {
      mask -= 0.05f;
    }
    mask += val / 2.0f;
    new_mask[i] = mask;
  }
  mask::clamp_mask(new_mask);
}

/* The same as `sculpt_filter_mask.cc`'s #apply_new_mask_mesh. */
void apply_new_mask_mesh(const Depsgraph &depsgraph,
                         Object &object,
                         const IndexMask &node_mask,
                         const OffsetIndices<int> node_verts,
                         const Span<float> new_mask,
                         MutableSpan<float> mask)
{
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  MutableSpan<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  Array<bool> node_changed(node_mask.min_array_size(), false);
  node_mask.foreach_index(
      [&](const int i, const int pos) {
        const Span<int> verts = nodes[i].verts();
        const Span<float> new_node_mask = new_mask.slice(node_verts[pos]);
        if (array_utils::indexed_data_equal<float>(mask, verts, new_node_mask)) {
          return;
        }
        undo::push_node(depsgraph, object, &nodes[i], undo::Type::Mask);
        scatter_data_mesh(new_node_mask, verts, mask);
        bke::pbvh::node_update_mask_mesh(mask, nodes[i]);
        node_changed[i] = true;
      },
      exec_mode::grain_size(1));
  IndexMaskMemory memory;
  pbvh.tag_masks_changed(IndexMask::from_bools(node_changed, memory));
}

}  // namespace

bool filter_mesh(const Depsgraph &depsgraph,
                 Object &object,
                 const IndexMask &node_mask,
                 const int filter_type,
                 const int iterations)
{
  if (!ELEM(filter_type, 0, 1, 2, 3) || SHARIT_DEV_SWITCH("mask_filter_cache_off_")) {
    return false;
  }
  bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  Mesh &mesh = *id_cast<Mesh *>(object.data);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const GroupedSpan<int> vert_to_face_map = mesh.vert_to_face_map();
  bke::MutableAttributeAccessor attributes = mesh.attributes_for_write();
  const VArraySpan hide_vert = *attributes.lookup<bool>(".hide_vert", bke::AttrDomain::Point);
  const VArraySpan hide_poly = *attributes.lookup<bool>(".hide_poly", bke::AttrDomain::Face);
  bke::SpanAttributeWriter mask = attributes.lookup_for_write_span<float>(".sculpt_mask");
  if (!mask) {
    return false;
  }

  Array<int> node_vert_offset_data;
  const OffsetIndices node_offsets = create_node_vert_offsets(
      nodes, node_mask, node_vert_offset_data);
  Array<float> new_masks(node_offsets.total_size());

  /* The neighbors, once. */
  NodeNeighbors neighbors;
  neighbors.offsets.reinitialize(node_mask.size());
  neighbors.data.reinitialize(node_mask.size());
  node_mask.foreach_index(
      [&](const int i, const int pos) {
        calc_vert_neighbors(faces,
                            corner_verts,
                            vert_to_face_map,
                            hide_poly,
                            nodes[i].verts(),
                            neighbors.offsets[pos],
                            neighbors.data[pos]);
      },
      exec_mode::grain_size(1));

  threading::EnumerableThreadSpecific<Vector<float>> all_node_masks;
  for ([[maybe_unused]] const int iteration : IndexRange(iterations)) {
    node_mask.foreach_index(
        [&](const int i, const int pos) {
          const Span<int> verts = nodes[i].verts();
          const GroupedSpan<int> vert_neighbors = neighbors.get(pos);
          const MutableSpan<float> new_mask = new_masks.as_mutable_span().slice(node_offsets[pos]);
          switch (filter_type) {
            case 0: { /* Smooth: as `smooth_mask_mesh`. */
              Vector<float> &node_mask_values = all_node_masks.local();
              node_mask_values.resize(verts.size());
              const MutableSpan<float> node_masks = node_mask_values;
              gather_data_mesh(mask.span.as_span(), verts, node_masks);
              smooth::neighbor_data_average_mesh(mask.span.as_span(), vert_neighbors, new_mask);
              mask::mix_new_masks(new_mask, 0.5f, node_masks);
              copy_old_hidden_mask_mesh(verts, hide_vert, mask.span, node_masks);
              mask::clamp_mask(node_masks);
              new_mask.copy_from(node_masks);
              break;
            }
            case 1: { /* Sharpen: as `sharpen_mask_mesh`. */
              Vector<float> &node_mask_values = all_node_masks.local();
              node_mask_values.resize(verts.size());
              const MutableSpan<float> node_masks = node_mask_values;
              gather_data_mesh(mask.span.as_span(), verts, node_masks);
              smooth::neighbor_data_average_mesh(mask.span.as_span(), vert_neighbors, new_mask);
              sharpen_masks(node_masks, new_mask);
              copy_old_hidden_mask_mesh(verts, hide_vert, mask.span, new_mask);
              break;
            }
            case 2: { /* Grow: as `grow_mask_mesh`. */
              for (const int v : verts.index_range()) {
                new_mask[v] = mask.span[verts[v]];
                for (const int neighbor : vert_neighbors[v]) {
                  new_mask[v] = std::max(mask.span[neighbor], new_mask[v]);
                }
              }
              copy_old_hidden_mask_mesh(verts, hide_vert, mask.span, new_mask);
              break;
            }
            case 3: { /* Shrink: as `shrink_mask_mesh`. */
              for (const int v : verts.index_range()) {
                new_mask[v] = mask.span[verts[v]];
                for (const int neighbor : vert_neighbors[v]) {
                  new_mask[v] = std::min(mask.span[neighbor], new_mask[v]);
                }
              }
              copy_old_hidden_mask_mesh(verts, hide_vert, mask.span, new_mask);
              break;
            }
          }
        },
        exec_mode::grain_size(1));
    apply_new_mask_mesh(depsgraph, object, node_mask, node_offsets, new_masks, mask.span);
  }
  mask.finish();
  return true;
}

}  // namespace blender::ed::sculpt_paint::mask::sharit

/* SPDX-FileCopyrightText: 2023 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 */

#pragma once

#include <array>

#include "BLI_enum_flags.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_vector.hh"

namespace blender {

struct GPUMaterial;
struct Object;
namespace gpu {
class Batch;
class StorageBuf;
class VertBuf;
}

namespace draw {

struct SculptBatch {
  gpu::Batch *batch;
  int material_slot;
  int debug_index;
  /**
   * iPad, dense meshes with face sets: the face set colors per triangle (the overlay's
   * `overlay_sculpt_mask_tris` shader reads `fset_tri_colors[first_tri + gl_PrimitiveID]`);
   * null where the face sets come per vertex with the batch.
   */
  gpu::StorageBuf *face_set_tri_colors = nullptr;
  int first_tri = 0;
  /** SHARiT (F6): see #pbvh::DrawCache::MergedBatch::wire_edge_tris. */
  gpu::StorageBuf *wire_edge_tris = nullptr;
  /**
   * iPad, dense meshes with flat and smooth faces: the batch holds only flat faces, whose normals
   * the engine takes from derivatives (as `pbvh_grids_flat_from_derivatives` for all faces).
   */
  bool flat_normals = false;
  /**
   * iPad, dense meshes with a face-domain color attribute: one color per triangle, from
   * `first_tri` on (see #pbvh::DrawCache::MergedBatch::face_colors); the batch has no color.
   */
  gpu::StorageBuf *face_colors = nullptr;
  /** Flat part of a mixed mesh: face normals per triangle from `first_normal_tri` on (see
   * #pbvh::DrawCache::MergedBatch::face_normals); null: derivatives. */
  gpu::VertBuf *face_normals = nullptr;
  int first_normal_tri = 0;
  /** Drawn by face corner, positions and normals pulled by the vertex shader (see
   * #pbvh::DrawCache::MergedBatch::pull_corner_verts); null: ordinary vertex buffers. */
  gpu::VertBuf *pull_corner_verts = nullptr;
  gpu::VertBuf *pull_positions = nullptr;
  gpu::VertBuf *pull_normals = nullptr;
  float3 debug_color();
};

enum SculptBatchFeature {
  SCULPT_BATCH_DEFAULT = 0,
  SCULPT_BATCH_WIREFRAME = 1 << 0,
  SCULPT_BATCH_MASK = 1 << 1,
  SCULPT_BATCH_FACE_SET = 1 << 2,
  SCULPT_BATCH_VERTEX_COLOR = 1 << 3,
  SCULPT_BATCH_UV = 1 << 4
};
ENUM_OPERATORS(SculptBatchFeature);

/** Used by engines that don't use GPUMaterials, like the Workbench and Overlay engines. */
Vector<SculptBatch> sculpt_batches_get(const Object *ob, SculptBatchFeature features);

/**
 * SHARiT (F3, "Redraw only what changed"): while set, the sculpt batches are made for the nodes
 * these frustum planes show (world space, as #View::frustum_planes_get gives them) instead of the
 * view's: a partial frame draws only the nodes its rectangle shows. Set by the sculpt renderer
 * around its #sculpt_batches_get call; nullptr puts the view's back. Main thread.
 */
void sharit_sculpt_cull_planes_set(const std::array<float4, 6> *planes);
/**
 * SHARiT (F6): while set, dense meshes don't take the coarse level while the view moves (F4): the
 * sculpt renderer sets it around its sculpt batches when it draws the wireframe in its pass.
 */
void sharit_sculpt_lod_block_set(bool block);
/**
 * SHARiT (F6): while set, dense meshes' merged batches carry each triangle's face-edge bits
 * (#SculptBatch::wire_edge_tris): the sculpt renderer sets it around its sculpt batches when it
 * draws the wireframe of a mesh with triangles or n-gons.
 */
void sharit_sculpt_wire_edges_set(bool wanted);
bool sharit_sculpt_wire_edges_wanted();

/**
 * iPad: a multires object whose faces are all flat shaded is drawn with shared vertices (4x less
 * vertex data than one vertex per quad corner); engines that shade it take the face normal from
 * the position's derivatives (Workbench: `WB_FLAT_NORMAL_FLAG`). Always false elsewhere.
 */
bool pbvh_grids_flat_from_derivatives(const Object &object);

/** Used by EEVEE. */
Vector<SculptBatch> sculpt_batches_per_material_get(const Object *ob,
                                                    Span<const GPUMaterial *> materials);

}  // namespace draw
}  // namespace blender

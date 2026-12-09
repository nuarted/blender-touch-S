/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT sculpt renderer: resource slots and draw flags shared by the engine and its shader.
 */

#pragma once

/** Per draw: base color (rgb) and the first triangle in the face normals (alpha's bits). */
#define SS_DRAW_DATA_SLOT 0
/** Diffuse (layer 0) and specular (layer 1) matcap, as Workbench's `WB_MATCAP_SLOT`. */
#define SS_MATCAP_SLOT 2
/** Face normals per triangle (flat faces of dense meshes with flat and smooth faces). */
#define SS_FACE_NORMAL_SLOT 12
/** Face set colors per triangle, packed RGBA8 (dense meshes with face sets, merged draws; the
 * overlay's `fset_tri_colors`). */
#define SS_FACE_SET_TRI_SLOT 13

/** A draw's tints (plan phase S2), in its second draw-data entry's green bits (minus
 * 0x40000000): none, mask and face sets per vertex (the batch's `msk` and `fset`), or the face
 * sets per triangle from #SS_FACE_SET_TRI_SLOT. */
/* F6 wires (`VertOut::wire_mode`): none, or a multires grid's quad edges (from each vertex's place
 * in its grid: direct drawing's indices into all the grids' vertices). */
#define SS_WIRE_NONE 0
#define SS_WIRE_GRID_QUADS 1
/* A dense mesh of quads, each split (0, 1, 2), (0, 2, 3) (`mesh_tessellate.cc`): from the
 * barycentric coordinates, the diagonal left out by the triangle's parity. */
#define SS_WIRE_TRI_QUADS 2
/* Dynamic topology: triangles only, every edge a face's edge (`create_lines_index_bmesh`). */
#define SS_WIRE_TRIS 3
/* A dense mesh with triangles or n-gons: each triangle's face-edge bits from #SS_WIRE_EDGE_SLOT
 * (`ensure_direct_wire_edge_tris`, 10 triangles a word, bit k the edge across from vertex k). */
#define SS_WIRE_TRI_MASK 4
#define SS_WIRE_EDGE_SLOT 14

#define SS_TINT_NONE 0
#define SS_TINT_VERTEX 1
#define SS_TINT_TRIANGLE 2

/** On a draw's custom ID: flat shaded, normals from the view-space position's derivatives. */
#define SS_FLAT_NORMAL_FLAG (1 << 30)
/** On a draw's custom ID: normals per triangle from the face normals buffer. */
#define SS_FACE_NORMAL_FLAG (1 << 29)

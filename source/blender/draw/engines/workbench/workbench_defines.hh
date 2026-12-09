/* SPDX-FileCopyrightText: 2023 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 */

#pragma once

#define WB_RESOLVE_GROUP_SIZE 8

/* Resources bind slots. */

/* Textures. */
/* Slot 0-1 are reserved by curves and pointcloud attributes. */
#define WB_MATCAP_SLOT 2
#define WB_TEXTURE_SLOT 3
#define WB_TILE_ARRAY_SLOT 4
#define WB_TILE_DATA_SLOT 5
#define WB_CURVES_UV_SLOT 6
#define WB_CURVES_COLOR_SLOT 7

/* UBOs (Storage buffers in Workbench Next). */
#define WB_MATERIAL_SLOT 0
#define WB_WORLD_SLOT 1
/** iPad, dense sculpt meshes: face-domain colors per triangle (`face_colors`). */
#define WB_FACE_COLOR_SLOT 13
/** iPad, dense sculpt meshes with flat and smooth faces: flat faces' normals per triangle. */
#define WB_FACE_NORMAL_SLOT 12
/**
 * iPad, dense sculpt meshes drawn by face corner (UVs, corner colors): the corners' vertices and
 * the vertices' positions and normals, pulled by the vertex shader (`PulledVerts`).
 */
#define WB_PULL_CORNER_VERT_SLOT 4
#define WB_PULL_POSITION_SLOT 5
#define WB_PULL_NORMAL_SLOT 6

[[maybe_unused]] static constexpr int WORKBENCH_LIGHTING_STUDIO = 0;
[[maybe_unused]] static constexpr int WORKBENCH_LIGHTING_MATCAP = 1;
[[maybe_unused]] static constexpr int WORKBENCH_LIGHTING_FLAT = 2;

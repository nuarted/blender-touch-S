/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 */

#include <array>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <string>

#include "BLI_map.hh"
#include "BLI_set.hh"
#include "BLI_math_vector.hh"
#include "BLI_task.hh"
#include "BLI_vector.hh"

#include "BKE_mesh.hh"

#include "sharit_dense_lod.hh"

namespace blender::draw {

static uint64_t edge_key(const int a, const int b)
{
  return a < b ? (uint64_t(uint32_t(a)) << 32) | uint32_t(b) :
                 (uint64_t(uint32_t(b)) << 32) | uint32_t(a);
}

/** Rotated so the smallest index comes first (same winding): equal triangles get equal keys. */
static int3 tri_key(const int a, const int b, const int c)
{
  if (a < b && a < c) {
    return int3(a, b, c);
  }
  if (b < c) {
    return int3(b, c, a);
  }
  return int3(c, a, b);
}

/**
 * One node's coarse triangles at every level into \a r_tris (level after level, the end of each
 * in \a r_level_ends); returns its mean edge length.
 */
static float node_lod(const Span<float3> positions,
                      const OffsetIndices<int> faces,
                      const Span<int3> corner_tris,
                      const Span<int> corner_verts,
                      const Span<bool> hide_poly,
                      const Span<int> node_faces,
                      Vector<uint> &r_tris,
                      std::array<int64_t, DenseLod::levels_num> &r_level_ends)
{
  r_level_ends.fill(0);
  Vector<int3, 0> tris;
  for (const int face : node_faces) {
    if (!hide_poly.is_empty() && hide_poly[face]) {
      continue;
    }
    for (const int3 &tri : corner_tris.slice(bke::mesh::face_triangles_range(faces, face))) {
      tris.append(int3(corner_verts[tri[0]], corner_verts[tri[1]], corner_verts[tri[2]]));
    }
  }
  if (tris.is_empty()) {
    return 0.0f;
  }
  /* Edges used once: their vertices stay. Also the mean edge length. */
  Map<uint64_t, int> edge_uses;
  edge_uses.reserve(tris.size() * 2);
  double edge_sum = 0.0;
  for (const int3 &tri : tris) {
    for (int k = 0; k < 3; k++) {
      const int a = tri[k], b = tri[(k + 1) % 3];
      int &uses = edge_uses.lookup_or_add(edge_key(a, b), 0);
      if (uses++ == 0) {
        edge_sum += math::distance(positions[a], positions[b]);
      }
    }
  }
  const float mean_edge = float(edge_sum / double(edge_uses.size()));
  Set<int> fixed;
  for (const auto item : edge_uses.items()) {
    if (item.value == 1) {
      fixed.add(int(item.key >> 32));
      fixed.add(int(item.key & 0xFFFFFFFFu));
    }
  }
  /* Level l: clusters on cells 2^l times the mean edge (about 2^l x 2^l vertices each). */
  for (const int level : IndexRange(DenseLod::levels_num)) {
    const float cell = std::max(mean_edge * float(2 << level), 1e-12f);
    const float inv_cell = 1.0f / cell;
    Map<int3, int> cell_rep;
    Map<int, int> rep_cache;
    const auto rep_of = [&](const int v) -> int {
      if (fixed.contains(v)) {
        return v;
      }
      if (const int *rep = rep_cache.lookup_ptr(v)) {
        return *rep;
      }
      const float3 &co = positions[v];
      const int3 key(int(std::floor(co.x * inv_cell)),
                     int(std::floor(co.y * inv_cell)),
                     int(std::floor(co.z * inv_cell)));
      const int rep = cell_rep.lookup_or_add(key, v);
      rep_cache.add(v, rep);
      return rep;
    };
    Set<int3> seen;
    for (const int3 &tri : tris) {
      const int a = rep_of(tri[0]), b = rep_of(tri[1]), c = rep_of(tri[2]);
      if (a == b || b == c || c == a || !seen.add(tri_key(a, b, c))) {
        continue;
      }
      r_tris.append(uint(a));
      r_tris.append(uint(b));
      r_tris.append(uint(c));
    }
    r_level_ends[level] = r_tris.size();
  }
  return mean_edge;
}

void sharit_dense_lod_build(const Span<float3> positions,
                            const OffsetIndices<int> faces,
                            const Span<int3> corner_tris,
                            const Span<int> corner_verts,
                            const Span<bool> hide_poly,
                            const Span<Span<int>> node_faces,
                            DenseLod &r_lod)
{
  const int64_t nodes_num = node_faces.size();
  Array<Vector<uint>> per_node(nodes_num);
  Array<std::array<int64_t, DenseLod::levels_num>> level_ends(nodes_num);
  r_lod.mean_edge.reinitialize(nodes_num);
  threading::parallel_for(IndexRange(nodes_num), 8, [&](const IndexRange range) {
    for (const int64_t i : range) {
      r_lod.mean_edge[i] = node_lod(positions,
                                    faces,
                                    corner_tris,
                                    corner_verts,
                                    hide_poly,
                                    node_faces[i],
                                    per_node[i],
                                    level_ends[i]);
    }
  });
  /* Level-major: all nodes' level 1, then all nodes' level 2, ... */
  const int levels = DenseLod::levels_num;
  r_lod.offsets.reinitialize(levels * nodes_num + 1);
  r_lod.offsets[0] = 0;
  for (const int level : IndexRange(levels)) {
    for (const int64_t i : IndexRange(nodes_num)) {
      const int64_t begin = level == 0 ? 0 : level_ends[i][level - 1];
      const int64_t slot = level * nodes_num + i;
      r_lod.offsets[slot + 1] = r_lod.offsets[slot] + (level_ends[i][level] - begin);
    }
  }
  r_lod.indices.reinitialize(r_lod.offsets.last());
  threading::parallel_for(IndexRange(nodes_num), 64, [&](const IndexRange range) {
    for (const int64_t i : range) {
      for (const int level : IndexRange(levels)) {
        const int64_t begin = level == 0 ? 0 : level_ends[i][level - 1];
        const int64_t size = level_ends[i][level] - begin;
        const int64_t slot = level * nodes_num + i;
        r_lod.indices.as_mutable_span()
            .slice(r_lod.offsets[slot], size)
            .copy_from(per_node[i].as_span().slice(begin, size));
      }
    }
  });
}

void sharit_dense_lod_log(const char *line)
{
  const char *home = getenv("HOME");
  if (home == nullptr) {
    return;
  }
  const std::string path = std::string(home) + "/Documents/dense_lod.log";
  if (FILE *f = fopen(path.c_str(), "a")) {
    fputs(line, f);
    fclose(f);
  }
}

}  // namespace blender::draw

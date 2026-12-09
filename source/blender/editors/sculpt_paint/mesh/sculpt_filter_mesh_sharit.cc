/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT (plan step F6): see `sculpt_filter_mesh_sharit.hh`.
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include "BLI_enumerable_thread_specific.hh"
#include "BLI_index_mask.hh"
#include "BLI_math_base.hh"
#include "BLI_math_vector.hh"
#include "BLI_task.hh"

#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <string>

#include "BKE_attribute.hh"
#include "BKE_mesh.hh"
#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"

#include "DNA_mesh_types.h"
#include "DNA_object_types.h"

#include "mesh_brush_common.hh"
#include "sculpt_face_set.hh"
#include "sculpt_filter.hh"
#include "sculpt_filter_mesh_sharit.hh"
#include "sculpt_intern.hh"
#include "sculpt_smooth.hh"

#include "BLI_sharit_dev_switch.hh"

namespace blender::ed::sculpt_paint::filter::sharit {

namespace {

std::unique_ptr<MeshNeighbors> build(const Object &object, const IndexMask &node_mask)
{
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Mesh &mesh = *id_cast<const Mesh *>(object.data);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const GroupedSpan<int> vert_to_face_map = mesh.vert_to_face_map();
  const bke::AttributeAccessor attributes = mesh.attributes();
  const VArraySpan hide_poly = *attributes.lookup<bool>(".hide_poly", bke::AttrDomain::Face);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();

  auto neighbors = std::make_unique<MeshNeighbors>();
  neighbors->offsets.reinitialize(node_mask.size());
  neighbors->data.reinitialize(node_mask.size());
  node_mask.foreach_index(
      [&](const int i, const int pos) {
        calc_vert_neighbors(faces,
                            corner_verts,
                            vert_to_face_map,
                            hide_poly,
                            nodes[i].verts(),
                            neighbors->offsets[pos],
                            neighbors->data[pos]);
      },
      exec_mode::grain_size(1));
  return neighbors;
}

/** Test aid (`filter_neighbors_verify_`): the kept neighbors against ones found afresh, the
 * result appended to `Documents/run/filter_neighbors_verify.txt`. */
void verify(const Object &object, const IndexMask &node_mask, const MeshNeighbors &kept)
{
  const std::unique_ptr<MeshNeighbors> fresh = build(object, node_mask);
  int differ = 0;
  for (const int pos : IndexRange(node_mask.size())) {
    if (kept.offsets[pos].as_span() != fresh->offsets[pos].as_span() ||
        kept.data[pos].as_span() != fresh->data[pos].as_span())
    {
      differ++;
    }
  }
  const char *home = getenv("HOME");
  if (home == nullptr) {
    return;
  }
  const std::string path = std::string(home) + "/Documents/run/filter_neighbors_verify.txt";
  if (FILE *f = fopen(path.c_str(), "a")) {
    fprintf(f, "checked %d nodes, %d differ\n", int(node_mask.size()), differ);
    fclose(f);
  }
}

}  // namespace

const MeshNeighbors *mesh_neighbors(const Object &object,
                                    Cache &cache,
                                    const IndexMask &node_mask)
{
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  /* Only for the run's own nodes: the kept neighbors are in its node mask's order. */
  if (pbvh.type() != bke::pbvh::Type::Mesh || &node_mask != &cache.node_mask ||
      SHARIT_DEV_SWITCH("filter_neighbors_off_"))
  {
    return nullptr;
  }
  if (!cache.sharit_neighbors || cache.sharit_neighbors->offsets.size() != node_mask.size()) {
    cache.sharit_neighbors = build(object, node_mask);
  }
  if (SHARIT_DEV_SWITCH("filter_neighbors_verify_")) {
    verify(object, node_mask, *cache.sharit_neighbors);
  }
  return cache.sharit_neighbors.get();
}

bool smooth_translations_mesh(const Depsgraph &depsgraph,
                              const Object &object,
                              Cache &cache,
                              const MutableSpan<float3> translations)
{
  const MeshNeighbors *kept = mesh_neighbors(object, cache, cache.node_mask);
  if (kept == nullptr) {
    return false;
  }
  /* As `enhance_details.cc`'s #calc_translations_faces. */
  struct LocalData {
    Vector<float3> new_positions;
    Vector<float3> translations;
  };
  const bke::pbvh::Tree &pbvh = *bke::object::pbvh_get(object);
  const Span<float3> positions_eval = bke::pbvh::vert_positions_eval(depsgraph, object);
  const Span<bke::pbvh::MeshNode> nodes = pbvh.nodes<bke::pbvh::MeshNode>();
  threading::EnumerableThreadSpecific<LocalData> all_tls;
  cache.node_mask.foreach_index(
      [&](const int i, const int pos) {
        LocalData &tls = all_tls.local();
        const Span<int> verts = nodes[i].verts();
        const GroupedSpan<int> neighbors = kept->get(pos);

        tls.new_positions.resize(verts.size());
        const MutableSpan<float3> new_positions = tls.new_positions;
        smooth::neighbor_data_average_mesh_check_loose(
            positions_eval, verts, neighbors, new_positions);

        tls.translations.resize(verts.size());
        const MutableSpan<float3> node_translations = tls.translations;
        translations_from_new_positions(new_positions, verts, positions_eval, node_translations);
        scatter_data_mesh(node_translations.as_span(), verts, translations);
      },
      exec_mode::grain_size(1));
  return true;
}


void sharpen_verify_mesh(const Object &object,
                         const Cache &cache,
                         const float strength,
                         const IndexMask &node_mask,
                         const Span<float3> before)
{
  /* #calc_sharpen_filter's Mesh case (no auto-masking, every axis, no stroke cache: the cases the
   * GPU takes), line for line, but every position read from `before`. */
  const Mesh &mesh = *id_cast<const Mesh *>(object.data);
  const Span<float3> now = mesh.vert_positions();
  const MeshAttributeData attribute_data(mesh);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const GroupedSpan<int> vert_to_face_map = mesh.vert_to_face_map();
  const Span<bke::pbvh::MeshNode> nodes = bke::object::pbvh_get(object)
                                              ->nodes<bke::pbvh::MeshNode>();
  struct LocalData {
    Vector<float> factors;
    Vector<float3> positions;
    Vector<int> neighbor_offsets;
    Vector<int> neighbor_data;
    Vector<float3> smooth_positions;
    Vector<float> sharpen_factors;
    Vector<float3> detail_directions;
    Vector<float3> translations;
    int64_t checked = 0;
    int64_t differ = 0;
    float max_diff = 0.0f;
  };
  threading::EnumerableThreadSpecific<LocalData> all_tls;
  node_mask.foreach_index(
      [&](const int node_index) {
        LocalData &tls = all_tls.local();
        const Span<int> verts = nodes[node_index].verts();
        const Span<float3> positions = gather_data_mesh(before, verts, tls.positions);

        tls.factors.resize(verts.size());
        const MutableSpan<float> factors = tls.factors;
        fill_factor_from_hide_and_mask(
            attribute_data.hide_vert, attribute_data.mask, verts, factors);
        scale_factors(factors, strength);
        for (float &factor : factors) {
          factor = std::clamp(factor, 0.0f, 0.5f);
        }

        const GroupedSpan<int> neighbors = calc_vert_neighbors(faces,
                                                               corner_verts,
                                                               vert_to_face_map,
                                                               attribute_data.hide_poly,
                                                               verts,
                                                               tls.neighbor_offsets,
                                                               tls.neighbor_data);

        tls.smooth_positions.resize(verts.size());
        const MutableSpan<float3> smooth_positions = tls.smooth_positions;
        smooth::neighbor_data_average_mesh_check_loose(
            before, verts, neighbors, smooth_positions);

        const Span<float> sharpen_factors = gather_data_mesh(
            cache.sharpen_factor.as_span(), verts, tls.sharpen_factors);

        tls.translations.resize(verts.size());
        const MutableSpan<float3> translations = tls.translations;
        for (const int i : verts.index_range()) {
          const int vert = verts[i];
          const float3 &position = before[vert];

          float3 disp_sharpen(0.0f);
          for (const int neighbor : neighbors[i]) {
            float3 disp_n = before[neighbor] - position;
            disp_n *= cache.sharpen_factor[neighbor];
            disp_sharpen += disp_n;
          }

          disp_sharpen *= (1.0f - sharpen_factors[i]);
          translations[i] = disp_sharpen;
        }

        const Span<float3> detail_directions = gather_data_mesh(
            cache.detail_directions.as_span(), verts, tls.detail_directions);
        /* #calc_sharpen_detail_translations. */
        for (const int i : positions.index_range()) {
          float3 disp_avg = smooth_positions[i] - positions[i];
          disp_avg = disp_avg * cache.sharpen_smooth_ratio * pow2f(sharpen_factors[i]);
          translations[i] += disp_avg;
          if (cache.sharpen_intensify_detail_strength > 0.0f) {
            float3 detail_strength = detail_directions[i];
            translations[i] += detail_strength * -cache.sharpen_intensify_detail_strength *
                               sharpen_factors[i];
          }
        }
        scale_translations(translations, factors);

        for (const int i : verts.index_range()) {
          const float3 expected = before[verts[i]] + translations[i];
          const float3 &got = now[verts[i]];
          tls.checked++;
          if (std::memcmp(&expected, &got, sizeof(float3)) != 0) {
            tls.differ++;
            tls.max_diff = std::max(tls.max_diff, math::reduce_max(math::abs(expected - got)));
          }
        }
      },
      exec_mode::grain_size(1));
  int64_t checked = 0, differ = 0;
  float max_diff = 0.0f;
  for (const LocalData &tls : all_tls) {
    checked += tls.checked;
    differ += tls.differ;
    max_diff = std::max(max_diff, tls.max_diff);
  }
  char line[160];
  std::snprintf(line,
                sizeof(line),
                "sharpen gpu vs cpu (mesh): %lld of %lld vertices differ, max %.3g",
                (long long)differ,
                (long long)checked,
                double(max_diff));
  bke::pbvh::sculpt_debug_log(line);
}

void surface_smooth_verify_mesh(const Object &object,
                                const Cache &cache,
                                const float strength,
                                const IndexMask &node_mask,
                                const Span<float3> before,
                                const Span<float3> laplacian_before)
{
  /* #calc_surface_smooth_filter's Mesh case (no auto-masking, every axis, no stroke cache: the cases
   * the GPU takes), line for line, with every position read from `before` and the Laplacian
   * displacements kept in a copy that starts as `laplacian_before`. */
  const Mesh &mesh = *id_cast<const Mesh *>(object.data);
  const Span<float3> now = mesh.vert_positions();
  const MeshAttributeData attribute_data(mesh);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const GroupedSpan<int> vert_to_face_map = mesh.vert_to_face_map();
  const Span<bke::pbvh::MeshNode> nodes = bke::object::pbvh_get(object)
                                              ->nodes<bke::pbvh::MeshNode>();
  const float alpha = cache.surface_smooth_shape_preservation;
  const float beta = cache.surface_smooth_current_vertex;
  Array<float3> all_laplacian_disp(laplacian_before);
  Array<float3> expected(before);
  struct LocalData {
    Vector<float> factors;
    Vector<float3> positions;
    Vector<int> neighbor_offsets;
    Vector<int> neighbor_data;
    Vector<float3> average_positions;
    Vector<float3> laplacian_disp;
    Vector<float3> translations;
  };
  threading::EnumerableThreadSpecific<LocalData> all_tls;
  auto calc_factors = [&](const Span<int> verts, const MutableSpan<float> factors) {
    fill_factor_from_hide_and_mask(attribute_data.hide_vert, attribute_data.mask, verts, factors);
    scale_factors(factors, strength);
    for (float &factor : factors) {
      factor = std::clamp(factor, 0.0f, 1.0f);
    }
  };
  node_mask.foreach_index(
      [&](const int i) {
        LocalData &tls = all_tls.local();
        const Span<int> verts = nodes[i].verts();
        const Span<float3> positions = gather_data_mesh(before, verts, tls.positions);
        const OrigPositionData orig_data = orig_position_data_get_mesh(object, nodes[i]);
        tls.factors.resize(verts.size());
        const MutableSpan<float> factors = tls.factors;
        calc_factors(verts, factors);
        const GroupedSpan<int> neighbors = calc_vert_neighbors(faces,
                                                               corner_verts,
                                                               vert_to_face_map,
                                                               attribute_data.hide_poly,
                                                               verts,
                                                               tls.neighbor_offsets,
                                                               tls.neighbor_data);
        tls.average_positions.reinitialize(verts.size());
        const MutableSpan<float3> average_positions = tls.average_positions;
        smooth::neighbor_data_average_mesh_check_loose(
            before, verts, neighbors, average_positions);
        tls.laplacian_disp.reinitialize(verts.size());
        const MutableSpan<float3> laplacian_disp = tls.laplacian_disp;
        tls.translations.reinitialize(verts.size());
        const MutableSpan<float3> translations = tls.translations;
        smooth::surface_smooth_laplacian_step(
            positions, orig_data.positions, average_positions, alpha, laplacian_disp, translations);
        scale_translations(translations, factors);
        scatter_data_mesh(laplacian_disp.as_span(), verts, all_laplacian_disp.as_mutable_span());
        for (const int k : verts.index_range()) {
          expected[verts[k]] += translations[k];
        }
      },
      exec_mode::grain_size(1));
  node_mask.foreach_index(
      [&](const int i) {
        LocalData &tls = all_tls.local();
        const Span<int> verts = nodes[i].verts();
        tls.factors.resize(verts.size());
        const MutableSpan<float> factors = tls.factors;
        calc_factors(verts, factors);
        const MutableSpan<float3> laplacian_disp = gather_data_mesh(
            all_laplacian_disp.as_span(), verts, tls.laplacian_disp);
        const GroupedSpan<int> neighbors = calc_vert_neighbors(faces,
                                                               corner_verts,
                                                               vert_to_face_map,
                                                               attribute_data.hide_poly,
                                                               verts,
                                                               tls.neighbor_offsets,
                                                               tls.neighbor_data);
        tls.average_positions.resize(verts.size());
        const MutableSpan<float3> average_laplacian_disps = tls.average_positions;
        smooth::neighbor_data_average_mesh_check_loose(
            all_laplacian_disp.as_span(), verts, neighbors, average_laplacian_disps);
        tls.translations.resize(verts.size());
        const MutableSpan<float3> translations = tls.translations;
        smooth::surface_smooth_displace_step(
            laplacian_disp, average_laplacian_disps, beta, translations);
        scale_translations(translations, factors);
        for (const int k : verts.index_range()) {
          expected[verts[k]] += translations[k];
        }
      },
      exec_mode::grain_size(1));
  int64_t differ = 0, laplacian_differ = 0;
  float max_diff = 0.0f;
  for (const int64_t v : expected.index_range()) {
    if (std::memcmp(&expected[v], &now[v], sizeof(float3)) != 0) {
      differ++;
      max_diff = std::max(max_diff, math::reduce_max(math::abs(expected[v] - now[v])));
    }
    if (std::memcmp(&all_laplacian_disp[v], &cache.surface_smooth_laplacian_disp[v], sizeof(float3)) !=
        0)
    {
      laplacian_differ++;
    }
  }
  char line[200];
  std::snprintf(line,
                sizeof(line),
                "surface smooth gpu vs cpu (mesh): %lld of %lld vertices differ, max %.3g, "
                "laplacian %lld differ",
                (long long)differ,
                (long long)expected.size(),
                double(max_diff),
                (long long)laplacian_differ);
  bke::pbvh::sculpt_debug_log(line);
}

void relax_verify_mesh(const Object &object,
                       const float strength,
                       const IndexMask &node_mask,
                       const Span<float3> before,
                       const Span<float3> normals,
                       const bool face_sets_filter,
                       const bool relax_face_sets)
{
  const SculptSession &ss = *object.runtime->sculpt_session;
  const Mesh &mesh = *id_cast<const Mesh *>(object.data);
  const Span<float3> now = mesh.vert_positions();
  const MeshAttributeData attribute_data(mesh);
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int> corner_verts = mesh.corner_verts();
  const GroupedSpan<int> vert_to_face_map = mesh.vert_to_face_map();
  const Span<bke::pbvh::MeshNode> nodes = bke::object::pbvh_get(object)
                                              ->nodes<bke::pbvh::MeshNode>();
  struct LocalData {
    Vector<float> factors;
    Vector<float3> translations;
    int64_t checked = 0;
    int64_t differ = 0;
    float max_diff = 0.0f;
  };
  threading::EnumerableThreadSpecific<LocalData> all_tls;
  node_mask.foreach_index(
      [&](const int i) {
        LocalData &tls = all_tls.local();
        const Span<int> verts = nodes[i].verts();
        tls.factors.resize(verts.size());
        const MutableSpan<float> factors = tls.factors;
        fill_factor_from_hide_and_mask(
            attribute_data.hide_vert, attribute_data.mask, verts, factors);
        scale_factors(factors, strength);
        for (float &factor : factors) {
          factor = std::clamp(factor, 0.0f, 1.0f);
        }
        if (face_sets_filter) {
          face_set::filter_verts_with_unique_face_sets_mesh(
              vert_to_face_map, attribute_data.face_sets, relax_face_sets, verts, factors);
        }
        tls.translations.resize(verts.size());
        const MutableSpan<float3> translations = tls.translations;
        smooth::calc_relaxed_translations_faces(before,
                                                normals,
                                                faces,
                                                corner_verts,
                                                vert_to_face_map,
                                                ss.boundary_info_cache->verts,
                                                ss.boundary_info_cache->edges,
                                                attribute_data.face_sets,
                                                attribute_data.hide_poly,
                                                face_sets_filter && relax_face_sets,
                                                verts,
                                                factors,
                                                translations);
        for (const int k : verts.index_range()) {
          const float3 expected = before[verts[k]] + translations[k];
          const float3 &got = now[verts[k]];
          tls.checked++;
          if (std::memcmp(&expected, &got, sizeof(float3)) != 0) {
            tls.differ++;
            tls.max_diff = std::max(tls.max_diff, math::reduce_max(math::abs(expected - got)));
          }
        }
      },
      exec_mode::grain_size(1));
  int64_t checked = 0, differ = 0;
  float max_diff = 0.0f;
  for (const LocalData &tls : all_tls) {
    checked += tls.checked;
    differ += tls.differ;
    max_diff = std::max(max_diff, tls.max_diff);
  }
  char line[160];
  std::snprintf(line,
                sizeof(line),
                "relax gpu vs cpu (mesh): %lld of %lld vertices differ, max %.3g",
                (long long)differ,
                (long long)checked,
                double(max_diff));
  bke::pbvh::sculpt_debug_log(line);
}

}  // namespace blender::ed::sculpt_paint::filter::sharit

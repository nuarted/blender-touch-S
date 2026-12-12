/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 *
 * -=S=-: the Grease Pencil stroke being drawn gets buffers of its own
 * (`sharit_grease_pencil_stroke.hh`).
 */

#include "BKE_attribute.hh"
#include "BKE_curves.hh"
#include "BKE_grease_pencil.hh"
#include "BKE_material.hh"

#include "BLI_offset_indices.hh"
#include "BLI_sharit_dev_switch.hh"
#include "BLI_virtual_array.hh"

#include "DEG_depsgraph_query.hh"

#include "DNA_grease_pencil_types.h"
#include "DNA_material_types.h"
#include "DNA_object_types.h"

#include "DRW_render.hh"

#include "ED_grease_pencil.hh"

#include "GPU_batch.hh"

#include "MEM_guardedalloc.h"

#include "sharit_grease_pencil_stroke.hh"

namespace blender::draw {

/** Whether it is on, and how often each kind of buffers was built (the whole object's, the kept
 * ones, the stroke's own), for the tests. */
static bool g_stroke_cache_enabled = true;
static int g_stroke_cache_counts[3] = {0, 0, 0};

void grease_pencil_stroke_cache_count_whole_build()
{
  g_stroke_cache_counts[0]++;
}

void grease_pencil_geom_buffers_free(GreasePencilGeomBuffers &buffers)
{
  GPU_BATCH_DISCARD_SAFE(buffers.batch);
  GPU_VERTBUF_DISCARD_SAFE(buffers.vbo);
  GPU_VERTBUF_DISCARD_SAFE(buffers.vbo_col);
  GPU_INDEXBUF_DISCARD_SAFE(buffers.ibo);
  buffers = {};
}

struct GreasePencilStrokeCacheDrawing {
  int layer_index;
  int frame_number;
  int onion_id;
  float4x4 layer_to_object;
  /** The curves the kept buffers were built from (the stroke's own drawing: without it). */
  bke::CurvesGeometry curves;
};

struct GreasePencilStrokeCacheMaterial {
  const Material *material;
  int flag;
  int mode;
  int placement_mode;
  int placement_count;

  friend bool operator==(const GreasePencilStrokeCacheMaterial &a,
                         const GreasePencilStrokeCacheMaterial &b) = default;
};

struct GreasePencilStrokeCache {
  /* What the kept buffers were built for. */
  const bke::greasepencil::Drawing *drawing_orig = nullptr;
  bool on_back = false;
  Vector<GreasePencilStrokeCacheDrawing> drawings;
  Vector<GreasePencilStrokeCacheMaterial> materials;
  GreasePencilGeomBuffers kept;

  /* The stroke alone, and the curves of its drawing it was built from. */
  GreasePencilGeomBuffers stroke;
  bke::CurvesGeometry stroke_drawing_curves;

  GreasePencilStrokeSplit split = {};
};

/** Whether two curves hold the very same data: the same arrays, not equal ones. */
static bool curves_share_all_data(const bke::CurvesGeometry &a, const bke::CurvesGeometry &b)
{
  if (a.points_num() != b.points_num() || a.curves_num() != b.curves_num()) {
    return false;
  }
  if (a.curves_num() > 0 && a.offsets().data() != b.offsets().data()) {
    return false;
  }
  const bke::AttributeAccessor attributes_a = a.attributes();
  const bke::AttributeAccessor attributes_b = b.attributes();
  int count_b = 0;
  attributes_b.foreach_attribute([&](const bke::AttributeIter & /*iter*/) { count_b++; });
  int count_a = 0;
  bool same = true;
  attributes_a.foreach_attribute([&](const bke::AttributeIter &iter) {
    count_a++;
    const bke::GAttributeReader reader_a = iter.get();
    const bke::GAttributeReader reader_b = attributes_b.lookup(iter.name);
    if (!reader_a || !reader_b || reader_a.domain != reader_b.domain ||
        reader_a.varray.type() != reader_b.varray.type() ||
        reader_a.varray.size() != reader_b.varray.size())
    {
      same = false;
      iter.stop();
      return;
    }
    const CommonVArrayInfo info_a = reader_a.varray.common_info();
    const CommonVArrayInfo info_b = reader_b.varray.common_info();
    if (info_a.type != info_b.type) {
      same = false;
    }
    else if (info_a.type == CommonVArrayInfo::Type::Span) {
      same = info_a.data == info_b.data;
    }
    else if (info_a.type == CommonVArrayInfo::Type::Single) {
      same = reader_a.varray.type().is_equal(info_a.data, info_b.data);
    }
    else {
      same = false;
    }
    if (!same) {
      iter.stop();
    }
  });
  return same && count_a == count_b;
}

static Vector<GreasePencilStrokeCacheMaterial> stroke_cache_materials(Object &object)
{
  Vector<GreasePencilStrokeCacheMaterial> materials;
  for (const int i : IndexRange(object.totcol)) {
    const Material *material = BKE_object_material_get(&object, i + 1);
    const MaterialGPencilStyle *gp_style = BKE_gpencil_material_settings(&object, i + 1);
    materials.append({material,
                      int(gp_style->flag),
                      int(gp_style->mode),
                      int(gp_style->placement_mode),
                      int(gp_style->placement_count)});
  }
  return materials;
}

void grease_pencil_stroke_cache_free(GreasePencil &grease_pencil_orig)
{
  if (grease_pencil_orig.runtime == nullptr ||
      grease_pencil_orig.runtime->stroke_batch_cache == nullptr)
  {
    return;
  }
  GreasePencilStrokeCache *cache = grease_pencil_orig.runtime->stroke_batch_cache;
  grease_pencil_geom_buffers_free(cache->kept);
  grease_pencil_geom_buffers_free(cache->stroke);
  MEM_delete(cache);
  grease_pencil_orig.runtime->stroke_batch_cache = nullptr;
}

/** The drawing of the evaluated data that is the original data's \a drawing_orig. */
static const bke::greasepencil::Drawing *stroke_cache_drawing_eval(
    const GreasePencil &grease_pencil_orig,
    const GreasePencil &grease_pencil_eval,
    const bke::greasepencil::Drawing &drawing_orig)
{
  const Span<const GreasePencilDrawingBase *> drawings_orig = grease_pencil_orig.drawings();
  const Span<const GreasePencilDrawingBase *> drawings_eval = grease_pencil_eval.drawings();
  if (drawings_orig.size() != drawings_eval.size()) {
    return nullptr;
  }
  for (const int i : drawings_orig.index_range()) {
    if (drawings_orig[i]->type != GP_DRAWING || drawings_eval[i]->type != GP_DRAWING) {
      continue;
    }
    if (&reinterpret_cast<const GreasePencilDrawing *>(drawings_orig[i])->wrap() == &drawing_orig)
    {
      return &reinterpret_cast<const GreasePencilDrawing *>(drawings_eval[i])->wrap();
    }
  }
  return nullptr;
}

const GreasePencilStrokeSplit *DRW_cache_grease_pencil_stroke_split_get(const Scene *scene,
                                                                        Object *ob)
{
  using namespace blender::bke::greasepencil;
  GreasePencil &grease_pencil_eval = DRW_object_get_data_for_drawing<GreasePencil>(*ob);
  GreasePencil *grease_pencil_orig = DEG_get_original(&grease_pencil_eval);
  if (grease_pencil_orig == nullptr || grease_pencil_orig == &grease_pencil_eval ||
      grease_pencil_orig->runtime == nullptr)
  {
    return nullptr;
  }
  bke::GreasePencilRuntime &runtime = *grease_pencil_orig->runtime;
  const Drawing *drawing_orig = runtime.drawing_stroke_drawing;
  const auto no_split = [&]() -> const GreasePencilStrokeSplit * {
    grease_pencil_stroke_cache_free(*grease_pencil_orig);
    return nullptr;
  };
  if (!g_stroke_cache_enabled || SHARIT_DEV_SWITCH("gp_stroke_kept_off_") ||
      !runtime.is_drawing_stroke || drawing_orig == nullptr)
  {
    return no_split();
  }

  /* The stroke's drawing as it is evaluated: the original's own arrays (no modifier made others)
   * with the stroke as its last curve, or its first. */
  const Drawing *drawing_eval = stroke_cache_drawing_eval(
      *grease_pencil_orig, grease_pencil_eval, *drawing_orig);
  if (drawing_eval == nullptr) {
    return no_split();
  }
  const bke::CurvesGeometry &curves = drawing_eval->strokes();
  if (curves.curves_num() == 0 || curves.points_num() == 0 ||
      curves.positions().data() != drawing_orig->strokes().positions().data() ||
      curves.has_curve_with_type({CURVE_TYPE_BEZIER, CURVE_TYPE_NURBS, CURVE_TYPE_CATMULL_ROM}))
  {
    return no_split();
  }
  const bool on_back = runtime.drawing_stroke_on_back;
  const int stroke_curve = on_back ? 0 : curves.curves_num() - 1;

  const Vector<ed::greasepencil::DrawingInfo> drawings =
      ed::greasepencil::retrieve_visible_drawings(*scene, grease_pencil_eval, true);
  int stroke_drawing_i = -1;
  for (const int i : drawings.index_range()) {
    if (&drawings[i].drawing == drawing_eval) {
      if (stroke_drawing_i != -1 || drawings[i].onion_id != 0) {
        /* The drawing shows more than once (an onion skin of itself). */
        return no_split();
      }
      stroke_drawing_i = i;
    }
  }
  if (stroke_drawing_i == -1) {
    return no_split();
  }
  const ed::greasepencil::DrawingInfo &stroke_info = drawings[stroke_drawing_i];
  const OffsetIndices<int> points_by_curve = curves.points_by_curve();
  const Span<const Layer *> layers = grease_pencil_eval.layers();
  const Vector<GreasePencilStrokeCacheMaterial> materials = stroke_cache_materials(*ob);

  /* Are the kept buffers still what the whole build would make of everything but the stroke? */
  GreasePencilStrokeCache *cache = runtime.stroke_batch_cache;
  bool kept_valid = cache != nullptr && cache->kept.batch != nullptr &&
                    cache->drawing_orig == drawing_orig && cache->on_back == on_back &&
                    cache->split.drawing_index == stroke_drawing_i &&
                    cache->drawings.size() == drawings.size() && cache->materials == materials;
  for (int i = 0; kept_valid && i < drawings.size(); i++) {
    const ed::greasepencil::DrawingInfo &info = drawings[i];
    const GreasePencilStrokeCacheDrawing &kept = cache->drawings[i];
    if (kept.layer_index != info.layer_index || kept.frame_number != info.frame_number ||
        kept.onion_id != info.onion_id ||
        kept.layer_to_object != layers[info.layer_index]->to_object_space(*ob))
    {
      kept_valid = false;
    }
    else if (i != stroke_drawing_i) {
      kept_valid = curves_share_all_data(kept.curves, info.drawing.strokes());
    }
    else if (kept.curves.curves_num() + 1 != curves.curves_num()) {
      kept_valid = false;
    }
    else {
      const OffsetIndices<int> kept_points_by_curve = kept.curves.points_by_curve();
      const int shift = on_back ? 1 : 0;
      for (const int curve_i : kept.curves.curves_range()) {
        if (kept_points_by_curve[curve_i].size() != points_by_curve[curve_i + shift].size()) {
          kept_valid = false;
          break;
        }
      }
    }
  }

  if (!kept_valid) {
    /* A fill the stroke shares with other curves is drawn with them: the whole build. */
    const bke::AttributeAccessor attributes = curves.attributes();
    const VArray<int> fill_ids = *attributes.lookup_or_default<int>(
        "fill_id", bke::AttrDomain::Curve, 0);
    const int stroke_fill_id = fill_ids[stroke_curve];
    if (stroke_fill_id != 0) {
      for (const int curve_i : curves.curves_range()) {
        if (curve_i != stroke_curve && fill_ids[curve_i] == stroke_fill_id) {
          return no_split();
        }
      }
    }

    grease_pencil_stroke_cache_free(*grease_pencil_orig);
    cache = MEM_new<GreasePencilStrokeCache>(__func__);
    runtime.stroke_batch_cache = cache;
    cache->drawing_orig = drawing_orig;
    cache->on_back = on_back;
    cache->materials = materials;

    /* The stroke's drawing without the stroke. */
    Drawing drawing_without;
    drawing_without.strokes_for_write() = bke::curves_copy_curve_selection(
        curves, IndexRange(on_back ? 1 : 0, curves.curves_num() - 1), {});
    drawing_without.tag_topology_changed();

    Vector<ed::greasepencil::DrawingInfo> kept_drawings;
    for (const int i : drawings.index_range()) {
      const ed::greasepencil::DrawingInfo &info = drawings[i];
      const Drawing &drawing = (i == stroke_drawing_i) ? drawing_without : info.drawing;
      kept_drawings.append({drawing, info.layer_index, info.frame_number, info.onion_id});
      cache->drawings.append({info.layer_index,
                              info.frame_number,
                              info.onion_id,
                              layers[info.layer_index]->to_object_space(*ob),
                              drawing.strokes()});
    }
    grease_pencil_geom_buffers_build(*ob, grease_pencil_eval, kept_drawings, cache->kept);
    g_stroke_cache_counts[1]++;

    cache->split = {};
    cache->split.drawing_index = stroke_drawing_i;
    /* Where the stroke's first vertex is in the whole build: after the curves before it. */
    cache->split.first_vert = on_back ? cache->kept.drawing_first_vert[stroke_drawing_i] :
                                        cache->kept.drawing_curves_end_vert[stroke_drawing_i];
  }

  /* The stroke alone, when its drawing has changed since it was built. */
  if (cache->stroke.batch == nullptr ||
      !curves_share_all_data(cache->stroke_drawing_curves, curves))
  {
    grease_pencil_geom_buffers_free(cache->stroke);

    Drawing drawing_stroke;
    drawing_stroke.strokes_for_write() = bke::curves_copy_curve_selection(
        curves, IndexRange(stroke_curve, 1), {});
    drawing_stroke.tag_topology_changed();
    const ed::greasepencil::DrawingInfo info = {
        drawing_stroke, stroke_info.layer_index, stroke_info.frame_number, stroke_info.onion_id};
    grease_pencil_geom_buffers_build(*ob, grease_pencil_eval, Span(&info, 1), cache->stroke);
    g_stroke_cache_counts[2]++;
    cache->stroke_drawing_curves = curves;

    /* As the builder counts them: a vertex before and after the curve's points, one more for a
     * cyclic curve; two triangles for each of those points; the fill's triangles before them. */
    const int points_num = points_by_curve[stroke_curve].size();
    const bool is_cyclic = curves.cyclic()[stroke_curve] && points_num > 2;
    const bool is_visible = cache->stroke.drawing_curves_end_vert[0] > 0;
    const int stroke_verts_num = is_visible ? points_num + (is_cyclic ? 1 : 0) : 0;
    cache->split.verts_num = cache->stroke.drawing_curves_end_vert[0];
    cache->split.intersection_verts_num = cache->stroke.verts_num - cache->split.verts_num;
    cache->split.fill_triangles_num = cache->stroke.triangles_num - stroke_verts_num * 2;
  }

  cache->split.curve_index = stroke_curve;
  cache->split.kept_geom = cache->kept.batch;
  cache->split.kept_position_buf = cache->kept.vbo;
  cache->split.kept_color_buf = cache->kept.vbo_col;
  cache->split.stroke_geom = cache->stroke.batch;
  cache->split.stroke_position_buf = cache->stroke.vbo;
  cache->split.stroke_color_buf = cache->stroke.vbo_col;
  return &cache->split;
}

void DRW_cache_grease_pencil_stroke_split_debug(const bool *enable, int r_builds[3])
{
  if (enable != nullptr) {
    g_stroke_cache_enabled = *enable;
  }
  if (r_builds != nullptr) {
    for (int i = 0; i < 3; i++) {
      r_builds[i] = g_stroke_cache_counts[i];
    }
  }
}

}  // namespace blender::draw

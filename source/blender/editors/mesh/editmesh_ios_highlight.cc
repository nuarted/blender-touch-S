/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edmesh
 *
 * Native iOS interface: a selection highlight in Edit Mesh, done natively.
 *
 * - The component a tap would take (the nearest one under the Apple Pencil, as click-select
 *   finds it) shows in a flat red, yellow while Ctrl (D-pad right) is held: a tap would remove it.
 * - With proportional editing on, its falloff shows on the mesh's own surface: the Falloff Color
 *   at the selection fading to black at the radius, and black over the rest of the mesh, over the
 *   view's shading. The wires the falloff reaches show in the Wireframe Color, as strong as their
 *   weight; the selection shows over it in the Selected Color (in vertex mode the edges between
 *   selected vertices take the Vertex Mode Edges color). The component under the Pencil adds
 *   its own falloff (what a tap would make).
 *
 * The colors and sizes are the highlight's own defaults.
 */

#ifdef WITH_APPLE_CROSSPLATFORM

#  include <algorithm>
#  include <cmath>
#  include <queue>

#  include "DNA_object_types.h"
#  include "DNA_scene_types.h"
#  include "DNA_screen_types.h"
#  include "DNA_space_types.h"
#  include "DNA_userdef_types.h"
#  include "DNA_view3d_types.h"
#  include "DNA_windowmanager_types.h"

#  include "BLI_array.hh"
#  include "BLI_kdtree.hh"
#  include "BLI_map.hh"
#  include "BLI_math_matrix.hh"
#  include "BLI_math_vector.hh"
#  include "BLI_time.hh"
#  include "BLI_vector.hh"

#  include "BKE_context.hh"
#  include "BKE_editmesh.hh"
#  include "BKE_global.hh"
#  include "BKE_layer.hh"
#  include "BKE_screen.hh"

#  include "ED_mesh.hh"
#  include "ED_screen.hh"
#  include "ED_space_api.hh"
#  include "ED_view3d.hh"

#  include "GPU_immediate.hh"
#  include "GPU_matrix.hh"
#  include "GPU_state.hh"

#  include "UI_resources.hh"

#  include "WM_api.hh"
#  include "WM_sharit_frame.hh"
#  include "WM_types.hh"

#  include "bmesh.hh"

namespace blender {

/* The selection highlight's defaults. */
static constexpr float3 FALLOFF_COLOR = {0.802f, 0.459f, 0.0f};
static constexpr float FALLOFF_OPACITY = 0.7706f;
static constexpr float3 SELECTED_COLOR = {1.0f, 0.0f, 0.0f};
static constexpr float3 VERTEX_MODE_EDGE_COLOR = {0.9114f, 0.8986f, 0.352f};
static constexpr float3 WIRE_COLOR = {1.0f, 0.592f, 0.0f};
static constexpr float4 PRESELECT_ADD = {1.0f, 0.0f, 0.0f, 1.0f};
static constexpr float4 PRESELECT_REMOVE = {1.0f, 1.0f, 0.0f, 1.0f};
static constexpr float FACE_FILL = 0.4f;   /* A selected face's color over the gradient. */
static constexpr float FACE_ALPHA = 0.4f;  /* The highlighted face's fill. */
static constexpr float WIRE_WIDTH = 1.5f;  /* Pixels at interface scale 1. */
static constexpr float NUDGE = 0.01f;      /* Toward the eye: a share of the distance (ortho: size). */

/* -------------------------------------------------------------------- */
/** \name The Component Under the Pencil
 * \{ */

struct Hover {
  Object *object = nullptr;
  char type = 0; /* BM_VERT, BM_EDGE or BM_FACE. */
  int index = -1;
  bool remove = false;
  int2 mval = int2(INT_MIN);
  float4x4 persmat = float4x4::identity();
  ARegion *region = nullptr;
};
static Hover g_hover;

static void hover_clear(ARegion *region_to_redraw)
{
  if (g_hover.object != nullptr && region_to_redraw) {
    ED_region_tag_redraw(region_to_redraw);
  }
  g_hover = Hover();
}

void ED_mesh_ios_highlight_hover(bContext *C, const bool allowed, const int xy[2], const bool remove)
{
  wmWindow *win = CTX_wm_window(C);
  ARegion *region = CTX_wm_region(C);
  Object *obedit = CTX_data_edit_object(C);
  if (!allowed || win == nullptr || region == nullptr || region->regiondata == nullptr ||
      obedit == nullptr || obedit->type != OB_MESH)
  {
    hover_clear(region);
    return;
  }
  const int2 mval = int2(xy[0] - region->winrct.xmin, xy[1] - region->winrct.ymin);
  if (mval.x < 0 || mval.y < 0 || mval.x >= region->winx || mval.y >= region->winy) {
    hover_clear(region);
    return;
  }
  const RegionView3D *rv3d = static_cast<const RegionView3D *>(region->regiondata);
  const float4x4 persmat(rv3d->persmat);
  if (g_hover.region == region && g_hover.mval == mval && g_hover.persmat == persmat &&
      g_hover.remove == remove)
  {
    return; /* Nothing moved. */
  }

  ViewContext vc = em_setup_viewcontext(C);
  vc.mval[0] = mval.x;
  vc.mval[1] = mval.y;
  Vector<Base *> bases = BKE_view_layer_array_from_bases_in_edit_mode(
      *vc.bmain, vc.scene, vc.view_layer, vc.v3d);
  int base_index = -1;
  BMVert *eve = nullptr;
  BMEdge *eed = nullptr;
  BMFace *efa = nullptr;
  Hover found;
  found.region = region;
  found.mval = mval;
  found.persmat = persmat;
  found.remove = remove;
  if (EDBM_unified_findnearest(&vc, bases, &base_index, &eve, &eed, &efa) && base_index >= 0 &&
      base_index < bases.size())
  {
    Object *ob = bases[base_index]->object;
    BMesh *bm = BKE_editmesh_from_object(ob)->bm;
    BM_mesh_elem_index_ensure(bm, BM_VERT | BM_EDGE | BM_FACE);
    found.object = ob;
    if (efa) {
      found.type = BM_FACE;
      found.index = BM_elem_index_get(efa);
    }
    else if (eed) {
      found.type = BM_EDGE;
      found.index = BM_elem_index_get(eed);
    }
    else if (eve) {
      found.type = BM_VERT;
      found.index = BM_elem_index_get(eve);
    }
  }
  const bool changed = found.object != g_hover.object || found.type != g_hover.type ||
                       found.index != g_hover.index || found.remove != g_hover.remove;
  g_hover = found;
  if (changed) {
    ED_region_tag_redraw(region);
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Falloff Weights
 * \{ */

/** Blender's falloff shapes as the highlight draws them (distance / radius -> weight). */
static float falloff_value(const int mode, const float t)
{
  switch (mode) {
    case PROP_SMOOTH:
      return 1.0f - (3.0f * t * t - 2.0f * t * t * t);
    case PROP_SPHERE:
      return std::sqrt(std::max(0.0f, 1.0f - t * t));
    case PROP_ROOT:
      return std::sqrt(std::max(0.0f, 1.0f - t));
    case PROP_SHARP:
      return (1.0f - t) * (1.0f - t);
    case PROP_CONST:
      return 1.0f;
    case PROP_INVSQUARE:
      return 1.0f - t * t;
    case PROP_LIN:
    case PROP_RANDOM:
    default:
      return 1.0f - t;
  }
}

/**
 * Every vertex the falloff reaches from the picked ones (picked: 1; the rest: the falloff of
 * its distance from the nearest picked vertex on the picked region's border, straight or along
 * the edges when connected), 0 elsewhere.
 */
static void falloff_weights(BMesh *bm,
                            Span<float3> world,
                            Span<bool> picked,
                            const float radius,
                            const bool connected,
                            const int mode,
                            MutableSpan<float> r_weight)
{
  const int verts_num = bm->totvert;
  r_weight.fill(0.0f);
  Vector<int> border;
  BMIter iter;
  BMVert *v;
  int i;
  BM_ITER_MESH_INDEX (v, &iter, bm, BM_VERTS_OF_MESH, i) {
    if (!picked[i]) {
      continue;
    }
    r_weight[i] = 1.0f;
    BMIter edge_iter;
    BMEdge *e;
    BM_ITER_ELEM (e, &edge_iter, v, BM_EDGES_OF_VERT) {
      if (!picked[BM_elem_index_get(BM_edge_other_vert(e, v))]) {
        border.append(i);
        break;
      }
    }
  }
  if (border.is_empty()) {
    return;
  }
  Array<float> best(verts_num, FLT_MAX);
  if (connected) {
    using Item = std::pair<float, int>;
    std::priority_queue<Item, std::vector<Item>, std::greater<>> heap;
    for (const int b : border) {
      best[b] = 0.0f;
      heap.push({0.0f, b});
    }
    while (!heap.empty()) {
      const auto [d, index] = heap.top();
      heap.pop();
      if (d > best[index]) {
        continue;
      }
      BMVert *vert = BM_vert_at_index(bm, index);
      BMIter edge_iter;
      BMEdge *e;
      BM_ITER_ELEM (e, &edge_iter, vert, BM_EDGES_OF_VERT) {
        BMVert *other = BM_edge_other_vert(e, vert);
        const int o = BM_elem_index_get(other);
        if (BM_elem_flag_test(other, BM_ELEM_HIDDEN) || picked[o]) {
          continue;
        }
        const float nd = d + math::distance(world[o], world[index]);
        if (nd < radius && nd < best[o]) {
          best[o] = nd;
          heap.push({nd, o});
        }
      }
    }
  }
  else {
    KDTree<float3> *tree = kdtree_new<float3>(uint(verts_num));
    BM_ITER_MESH_INDEX (v, &iter, bm, BM_VERTS_OF_MESH, i) {
      if (!BM_elem_flag_test(v, BM_ELEM_HIDDEN)) {
        kdtree_insert(tree, i, world[i]);
      }
    }
    kdtree_balance(tree);
    for (const int b : border) {
      kdtree_range_search_cb<float3>(
          tree, world[b], radius, [&](const int index, const float3 & /*co*/, const float dist_sq) {
            const float d = std::sqrt(dist_sq);
            if (d < best[index]) {
              best[index] = d;
            }
            return true;
          });
    }
    kdtree_free(tree);
  }
  for (const int index : IndexRange(verts_num)) {
    if (picked[index] || best[index] >= radius) {
      continue;
    }
    const float w = falloff_value(mode, best[index] / radius);
    if (w > 0.0f) {
      r_weight[index] = std::min(w, 1.0f);
    }
  }
}

struct WeightCache {
  uint64_t key = 0;
  Array<float> weight;
};
static Map<const Object *, WeightCache> g_weights;

static uint64_t hash_mix(uint64_t h, const uint64_t v)
{
  return (h ^ (v + 0x9e3779b97f4a7c15ull + (h << 6) + (h >> 2)));
}

static uint64_t float_bits(const float f)
{
  uint32_t u;
  memcpy(&u, &f, sizeof(u));
  return u;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Drawing
 * \{ */

/** World places moved toward the eye (`times` steps): drawn over the surface, on its pixels. */
static float3 lift(const float3 &world, const RegionView3D *rv3d, const int times)
{
  float3 p = math::transform_point(float4x4(rv3d->viewmat), world);
  for (int k = 0; k < times; k++) {
    if (rv3d->is_persp) {
      p *= 1.0f - NUDGE;
    }
    else {
      p.z += NUDGE * rv3d->dist;
    }
  }
  return math::transform_point(float4x4(rv3d->viewinv), p);
}

static uint pos_format()
{
  return GPU_vertformat_attr_add(immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32_32);
}

static void bind_polyline(const GPUBuiltinShader shader, const float width)
{
  immBindBuiltinProgram(shader);
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  immUniform2fv("viewportSize", &viewport[2]);
  immUniform1f("lineWidth", width);
}

static void draw_points(Span<float3> points, const float4 &color, const float size)
{
  if (points.is_empty()) {
    return;
  }
  const uint pos = pos_format();
  GPU_program_point_size(true);
  immBindBuiltinProgram(GPU_SHADER_3D_POINT_UNIFORM_SIZE_UNIFORM_COLOR_AA);
  immUniform1f("size", size);
  immUniformColor4fv(color);
  immBegin(GPU_PRIM_POINTS, points.size());
  for (const float3 &p : points) {
    immVertex3fv(pos, p);
  }
  immEnd();
  immUnbindProgram();
  GPU_program_point_size(false);
}

static void draw_lines(Span<float3> ends, const float4 &color, const float width)
{
  if (ends.size() < 2) {
    return;
  }
  const uint pos = pos_format();
  bind_polyline(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR, width);
  immUniformColor4fv(color);
  immBegin(GPU_PRIM_LINES, ends.size());
  for (const float3 &p : ends) {
    immVertex3fv(pos, p);
  }
  immEnd();
  immUnbindProgram();
}

static void draw_tris(Span<float3> corners, const float4 &color)
{
  if (corners.size() < 3) {
    return;
  }
  const uint pos = pos_format();
  immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
  immUniformColor4fv(color);
  immBegin(GPU_PRIM_TRIS, corners.size());
  for (const float3 &p : corners) {
    immVertex3fv(pos, p);
  }
  immEnd();
  immUnbindProgram();
}

/** The falloff over one edit mesh: the gradient, the reached wires and the selection over it. */
static void draw_falloff(const bContext *C,
                         Object *ob,
                         const RegionView3D *rv3d,
                         const ToolSettings &ts,
                         const float vertex_size,
                         const float edge_width,
                         const float scale)
{
  BMEditMesh *em = BKE_editmesh_from_object(ob);
  if (em == nullptr || em->bm == nullptr) {
    return;
  }
  BMesh *bm = em->bm;
  BM_mesh_elem_index_ensure(bm, BM_VERT | BM_EDGE | BM_FACE);
  BM_mesh_elem_table_ensure(bm, BM_VERT);
  const int verts_num = bm->totvert;
  const float4x4 obmat = ob->object_to_world();

  Array<float3> world(verts_num);
  Array<bool> picked(verts_num, false);
  Array<bool> hover_picked(verts_num, false);
  bool any_hover = false;
  const float radius = std::max(ts.proportional_size, 1e-6f);
  const bool connected = (ts.proportional_edit & PROP_EDIT_CONNECTED) != 0;
  const int mode = ts.prop_mode;

  uint64_t key = hash_mix(uint64_t(verts_num), uint64_t(mode) | (uint64_t(connected) << 8));
  key = hash_mix(key, float_bits(radius));
  BMIter iter;
  BMVert *v;
  int i;
  BM_ITER_MESH_INDEX (v, &iter, bm, BM_VERTS_OF_MESH, i) {
    world[i] = math::transform_point(obmat, float3(v->co));
    if (BM_elem_flag_test(v, BM_ELEM_SELECT) && !BM_elem_flag_test(v, BM_ELEM_HIDDEN)) {
      picked[i] = true;
      key = hash_mix(key, uint64_t(i));
      key = hash_mix(key, float_bits(world[i].x) ^ (float_bits(world[i].y) << 1) ^
                              (float_bits(world[i].z) << 2));
    }
  }
  /* The component under the Pencil adds the falloff a tap on it would make. */
  if (g_hover.object == ob && g_hover.index >= 0) {
    auto seed = [&](BMVert *vert) {
      if (!BM_elem_flag_test(vert, BM_ELEM_HIDDEN)) {
        hover_picked[BM_elem_index_get(vert)] = true;
        any_hover = true;
      }
    };
    if (g_hover.type == BM_VERT && g_hover.index < bm->totvert) {
      seed(BM_vert_at_index(bm, g_hover.index));
    }
    else if (g_hover.type == BM_EDGE && g_hover.index < bm->totedge) {
      BM_mesh_elem_table_ensure(bm, BM_EDGE);
      BMEdge *e = BM_edge_at_index(bm, g_hover.index);
      seed(e->v1);
      seed(e->v2);
    }
    else if (g_hover.type == BM_FACE && g_hover.index < bm->totface) {
      BM_mesh_elem_table_ensure(bm, BM_FACE);
      BMFace *f = BM_face_at_index(bm, g_hover.index);
      BMIter loop_iter;
      BMLoop *l;
      BM_ITER_ELEM (l, &loop_iter, f, BM_LOOPS_OF_FACE) {
        seed(l->v);
      }
    }
    key = hash_mix(key, (uint64_t(g_hover.type) << 32) | uint64_t(g_hover.index));
  }

  WeightCache &cache = g_weights.lookup_or_add_default(ob);
  /* While a transform runs the weights it started with stay (as Blender's falloff does). */
  const bool hold = (G.moving & G_TRANSFORM_EDIT) && cache.weight.size() == verts_num;
  if (!hold && (cache.key != key || cache.weight.size() != verts_num)) {
    cache.key = key;
    cache.weight.reinitialize(verts_num);
    falloff_weights(bm, world, picked, radius, connected, mode, cache.weight);
    if (any_hover) {
      Array<float> hover_weight(verts_num);
      falloff_weights(bm, world, hover_picked, radius, connected, mode, hover_weight);
      for (const int index : IndexRange(verts_num)) {
        cache.weight[index] = std::max(cache.weight[index], hover_weight[index]);
      }
    }
  }
  const Span<float> weight = cache.weight;

  Array<float3> surface(verts_num);
  Array<float3> over(verts_num);
  for (const int index : IndexRange(verts_num)) {
    surface[index] = lift(world[index], rv3d, 1);
    over[index] = lift(world[index], rv3d, 2);
  }

  /* The gradient over the whole mesh: the Falloff Color at the selection to black. */
  {
    int tris_num = 0;
    for (const std::array<BMLoop *, 3> &tri : em->looptris) {
      tris_num += !BM_elem_flag_test(tri[0]->f, BM_ELEM_HIDDEN);
    }
    if (tris_num > 0) {
      GPUVertFormat *format = immVertexFormat();
      const uint pos = GPU_vertformat_attr_add(
          format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
      const uint col = GPU_vertformat_attr_add(
          format, "color", gpu::VertAttrType::SFLOAT_32_32_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_SMOOTH_COLOR);
      immBegin(GPU_PRIM_TRIS, tris_num * 3);
      for (const std::array<BMLoop *, 3> &tri : em->looptris) {
        if (BM_elem_flag_test(tri[0]->f, BM_ELEM_HIDDEN)) {
          continue;
        }
        for (const BMLoop *l : tri) {
          const int index = BM_elem_index_get(l->v);
          const float3 c = FALLOFF_COLOR * weight[index];
          immAttr4f(col, c.x, c.y, c.z, FALLOFF_OPACITY);
          immVertex3fv(pos, surface[index]);
        }
      }
      immEnd();
      immUnbindProgram();
    }
  }

  /* The wires the falloff reaches, as strong as their weight. */
  {
    Vector<std::pair<int, int>> wires;
    BMIter edge_iter;
    BMEdge *e;
    BM_ITER_MESH (e, &edge_iter, bm, BM_EDGES_OF_MESH) {
      if (BM_elem_flag_test(e, BM_ELEM_HIDDEN)) {
        continue;
      }
      const int a = BM_elem_index_get(e->v1), b = BM_elem_index_get(e->v2);
      if (weight[a] > 0.0f || weight[b] > 0.0f) {
        wires.append({a, b});
      }
    }
    if (!wires.is_empty()) {
      GPUVertFormat *format = immVertexFormat();
      const uint pos = GPU_vertformat_attr_add(
          format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
      const uint col = GPU_vertformat_attr_add(
          format, "color", gpu::VertAttrType::SFLOAT_32_32_32_32);
      bind_polyline(GPU_SHADER_3D_POLYLINE_SMOOTH_COLOR, WIRE_WIDTH * scale);
      immBegin(GPU_PRIM_LINES, wires.size() * 2);
      for (const auto &[a, b] : wires) {
        for (const int index : {a, b}) {
          immAttr4f(col, WIRE_COLOR.x, WIRE_COLOR.y, WIRE_COLOR.z, weight[index]);
          immVertex3fv(pos, over[index]);
        }
      }
      immEnd();
      immUnbindProgram();
    }
  }

  /* The selection over the gradient: one color for faces, edges and vertices. */
  const bool vert_mode = (ts.selectmode & SCE_SELECT_VERTEX) != 0;
  const bool edge_mode = (ts.selectmode & SCE_SELECT_EDGE) != 0;
  const bool face_mode = (ts.selectmode & SCE_SELECT_FACE) != 0;
  if (face_mode) {
    Vector<float3> corners;
    for (const std::array<BMLoop *, 3> &tri : em->looptris) {
      const BMFace *f = tri[0]->f;
      if (BM_elem_flag_test(f, BM_ELEM_SELECT) && !BM_elem_flag_test(f, BM_ELEM_HIDDEN)) {
        for (const BMLoop *l : tri) {
          corners.append(over[BM_elem_index_get(l->v)]);
        }
      }
    }
    draw_tris(corners, float4(SELECTED_COLOR, FACE_FILL));
  }
  {
    Vector<float3> ends;
    BMIter edge_iter;
    BMEdge *e;
    BM_ITER_MESH (e, &edge_iter, bm, BM_EDGES_OF_MESH) {
      if (BM_elem_flag_test(e, BM_ELEM_SELECT) && !BM_elem_flag_test(e, BM_ELEM_HIDDEN)) {
        ends.append(over[BM_elem_index_get(e->v1)]);
        ends.append(over[BM_elem_index_get(e->v2)]);
      }
    }
    const float3 shown = (vert_mode && !edge_mode) ? VERTEX_MODE_EDGE_COLOR : SELECTED_COLOR;
    draw_lines(ends, float4(shown, 1.0f), (edge_width + 1.0f) * scale);
  }
  if (vert_mode) {
    Vector<float3> points;
    for (const int index : IndexRange(verts_num)) {
      if (picked[index]) {
        points.append(over[index]);
      }
    }
    draw_points(points, float4(SELECTED_COLOR, 1.0f), (vertex_size + 2.0f) * scale);
  }
  UNUSED_VARS(C);
}

/** The component a tap would take, in flat red (yellow: a tap removes it), on top. */
static void draw_hover(Object *ob,
                       const float vertex_size,
                       const float edge_width,
                       const float scale)
{
  BMEditMesh *em = BKE_editmesh_from_object(ob);
  if (em == nullptr || em->bm == nullptr) {
    return;
  }
  BMesh *bm = em->bm;
  const float4x4 obmat = ob->object_to_world();
  const float4 color = g_hover.remove ? PRESELECT_REMOVE : PRESELECT_ADD;
  auto place = [&](const BMVert *vert) { return math::transform_point(obmat, float3(vert->co)); };
  const float line = (edge_width + 2.0f) * scale;
  if (g_hover.type == BM_VERT && g_hover.index < bm->totvert) {
    BM_mesh_elem_table_ensure(bm, BM_VERT);
    const float3 p = place(BM_vert_at_index(bm, g_hover.index));
    draw_points(Span<float3>(&p, 1), color, (vertex_size + 4.0f) * scale);
  }
  else if (g_hover.type == BM_EDGE && g_hover.index < bm->totedge) {
    BM_mesh_elem_table_ensure(bm, BM_EDGE);
    const BMEdge *e = BM_edge_at_index(bm, g_hover.index);
    const float3 ends[2] = {place(e->v1), place(e->v2)};
    draw_lines(Span<float3>(ends, 2), color, line);
  }
  else if (g_hover.type == BM_FACE && g_hover.index < bm->totface) {
    BM_mesh_elem_table_ensure(bm, BM_FACE);
    BMFace *f = BM_face_at_index(bm, g_hover.index);
    Vector<float3> corners;
    for (const std::array<BMLoop *, 3> &tri : em->looptris) {
      if (tri[0]->f == f) {
        for (const BMLoop *l : tri) {
          corners.append(place(l->v));
        }
      }
    }
    draw_tris(corners, float4(color.xyz(), FACE_ALPHA));
    Vector<float3> border;
    BMIter loop_iter;
    BMLoop *l;
    BM_ITER_ELEM (l, &loop_iter, f, BM_LOOPS_OF_FACE) {
      border.append(place(l->v));
      border.append(place(l->next->v));
    }
    draw_lines(border, color, line);
  }
}

static void highlight_draw(const bContext *C, ARegion *region, void * /*customdata*/)
{
  if (U.interface_style.style != USER_INTERFACE_STYLE_NATIVE_IOS) {
    return;
  }
  Object *obedit = CTX_data_edit_object(C);
  if (obedit == nullptr || obedit->type != OB_MESH) {
    return;
  }
  const RegionView3D *rv3d = static_cast<const RegionView3D *>(region->regiondata);
  Scene *scene = CTX_data_scene(C);
  ViewLayer *view_layer = CTX_data_view_layer(C);
  View3D *v3d = CTX_wm_view3d(C);
  if (rv3d == nullptr || scene == nullptr || view_layer == nullptr || scene->toolsettings == nullptr)
  {
    return;
  }
  const ToolSettings &ts = *scene->toolsettings;
  const float vertex_size = ui::theme::get_value_f(TH_VERTEX_SIZE);
  const float edge_width = ui::theme::get_value_f(TH_EDGE_WIDTH);
  const float scale = UI_SCALE_FAC;

  const GPUBlend old_blend = GPU_blend_get();
  const GPUDepthTest old_depth = GPU_depth_test_get();
  const bool old_mask = GPU_depth_mask_get();
  GPU_blend(GPU_BLEND_ALPHA);

  if (ts.proportional_edit & PROP_EDIT_USE) {
    /* Over the shading, never hiding what's drawn after it. */
    GPU_depth_test(GPU_DEPTH_LESS_EQUAL);
    GPU_depth_mask(false);
    Vector<Object *> objects = BKE_view_layer_array_from_objects_in_edit_mode_unique_data(
        *CTX_data_main(C), scene, view_layer, v3d);
    for (Object *ob : objects) {
      if (ob->type == OB_MESH) {
        draw_falloff(C, ob, rv3d, ts, vertex_size, edge_width, scale);
      }
    }
  }
  if (g_hover.object != nullptr && g_hover.region == region && g_hover.index >= 0 &&
      (g_hover.object->mode & OB_MODE_EDIT) && g_hover.object->type == OB_MESH)
  {
    GPU_depth_test(GPU_DEPTH_NONE);
    draw_hover(g_hover.object, vertex_size, edge_width, scale);
  }

  GPU_depth_mask(old_mask);
  GPU_depth_test(old_depth);
  GPU_blend(old_blend);
}

void ED_mesh_ios_highlight_register()
{
  static bool registered = false;
  if (registered) {
    return;
  }
  SpaceType *st = BKE_spacetype_from_id(SPACE_VIEW3D);
  ARegionType *art = st ? BKE_regiontype_from_id(st, RGN_TYPE_WINDOW) : nullptr;
  if (art == nullptr) {
    return;
  }
  void *handle = ED_region_draw_cb_activate(art, highlight_draw, nullptr, REGION_DRAW_POST_VIEW);
  /* Edit Mode only: SHARiT's own sculpt frame doesn't need it. */
  WM_sharit_frame_safe_callback_add(handle);
  registered = true;
}

void ED_mesh_ios_highlight_file_loaded()
{
  /* Every object from before is gone. */
  g_hover = Hover();
  g_weights.clear();
}

/** \} */

}  // namespace blender

#endif /* WITH_APPLE_CROSSPLATFORM */

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 *
 * -=S=- (12-09): the Grease Pencil stroke being drawn gets buffers of its own.
 *
 * Blender builds one set of buffers for a whole Grease Pencil object, every stroke of every
 * visible drawing, and builds it anew for every sample of the stroke the draw tool is drawing
 * (the evaluated copy of the object is made anew for each, and its draw cache with it). Over a
 * drawing of 300,000 points that was three quarters of each frame
 * (`notes/gp-stroke-cost-1209.md`): the Pencil's line fell seconds behind the Pencil.
 *
 * While the draw tool's stroke grows (#GreasePencilRuntime::is_drawing_stroke and
 * #GreasePencilRuntime::drawing_stroke_drawing on the original data), the buffers of everything
 * except that stroke are built once and kept, on the original data's runtime so they outlive the
 * evaluated copy, and the stroke gets small buffers of its own, built anew for each sample. Both
 * come from Blender's own builder (#grease_pencil_geom_buffers_build in
 * `draw_cache_impl_grease_pencil.cc`), given drawings that hold the object's curves without the
 * stroke and the stroke alone, so every vertex is what the whole build would have made. The
 * engine draws the stroke at its own place in the order (`gpencil::Instance::object_sync_do`).
 *
 * The kept buffers are only used while everything they were built from is unchanged: the same
 * drawings in sight (layer, frame, onion skin step), the same layer transforms, the same
 * material settings the builder reads, and for every other drawing the very same attribute
 * arrays (the cache holds them, so whoever writes to one has to copy it and the address
 * changes). The stroke's own drawing changes with every sample: there the draw tool's word is
 * taken that it writes only to the stroke, and the other curves are checked by their sizes. On
 * any difference, and when the stroke ends, the whole is built again, as Blender does. Only the
 * draw tool's stroke sets the runtime's fields: the Eraser, Tint and the sculpt tools, which
 * change other strokes, never have kept buffers.
 *
 * Off switch (bench builds): `gp_stroke_kept_off_`; then, and wherever the stroke can't be told
 * apart (modifiers, a fill shared with other curves, a drawing in sight twice), Blender's one
 * batch.
 */

#pragma once

#include "BLI_span.hh"
#include "BLI_vector.hh"

#include "ED_grease_pencil.hh"

#include "GPU_batch.hh"

namespace blender::draw {

/**
 * The buffers the Grease Pencil engine draws strokes and fills from, for a list of drawings:
 * what #grease_pencil_geom_buffers_build (Blender's own code, in
 * `draw_cache_impl_grease_pencil.cc`) makes.
 */
struct GreasePencilGeomBuffers {
  gpu::VertBuf *vbo = nullptr;
  gpu::VertBuf *vbo_col = nullptr;
  gpu::IndexBuf *ibo = nullptr;
  gpu::Batch *batch = nullptr;
  int verts_num = 0;
  int triangles_num = 0;
  /** Per drawing: its first vertex, and the vertex after its curves' last (where the points of
   * its fills' intersections begin). */
  Vector<int> drawing_first_vert;
  Vector<int> drawing_curves_end_vert;
};

void grease_pencil_geom_buffers_build(Object &object,
                                      const GreasePencil &grease_pencil,
                                      Span<ed::greasepencil::DrawingInfo> drawings,
                                      GreasePencilGeomBuffers &r_buffers);
void grease_pencil_geom_buffers_free(GreasePencilGeomBuffers &buffers);

/**
 * While the draw tool's stroke grows, the object's buffers in two parts: the kept ones of
 * everything except that stroke, and the stroke's own, built anew for each sample. Together they
 * hold what #DRW_cache_grease_pencil_get's one batch would: the stroke's part is cut out of the
 * kept batch's order at (#drawing_index, #curve_index) and starts at 0 in its own.
 */
struct GreasePencilStrokeSplit {
  gpu::Batch *kept_geom;
  gpu::VertBuf *kept_position_buf;
  gpu::VertBuf *kept_color_buf;
  gpu::Batch *stroke_geom;
  gpu::VertBuf *stroke_position_buf;
  gpu::VertBuf *stroke_color_buf;
  /** The stroke: which of the visible drawings (`retrieve_visible_drawings`' order), which
   * curve of it. */
  int drawing_index;
  int curve_index;
  /** Where the stroke's vertices are in the one batch: its first vertex, how many it has, and
   * how many its fill's intersection points add at its drawing's end. */
  int first_vert;
  int verts_num;
  int intersection_verts_num;
  /** The stroke's fill: its triangles, the first of the stroke's own batch. */
  int fill_triangles_num;

  /**
   * -=S=- (12-10, `gp_live_stroke`): the stroke grows in a geometry of its own
   * (`BKE_sharit_gp_live_stroke.hh`) and is not in the evaluated drawing until the lift. Then
   * no curve of the drawing is the stroke (#curve_in_drawing gives -1, #curve_index is the
   * drawing's curve count), and a reader draws it after the drawing's last curve, from its own
   * batch, with these values where it would read the stroke's curve attributes: its material
   * index ("material_index"), "hide_stroke"; it has no fill and is no fill guide (a stroke with
   * either is not drawn live), and \a verts_num already counts the extra vertex of a cyclic one.
   * The stroke is never on an onion skin drawing.
   */
  bool live;
  int live_material_index;
  bool live_hide_stroke;

  /** The curve of the visible drawing \a drawing_i that is the stroke, or -1. */
  int curve_in_drawing(const int drawing_i) const
  {
    return (drawing_i == drawing_index && !live) ? curve_index : -1;
  }
  /** Whether the visible drawing \a drawing_i is followed by the live stroke. */
  bool live_after_drawing(const int drawing_i) const
  {
    return live && drawing_i == drawing_index;
  }

  /**
   * The shader orders strokes by their first vertex's index in the one batch, with
   * `gp_stroke_index_offset` added (as for the old Grease Pencil's stroke buffer). What the kept
   * batch's strokes need added to be where the one batch has them: nothing up to the stroke,
   * the stroke's vertices for the curves after it in its drawing, those and its fill's
   * intersection points for the drawings after.
   */
  float index_offset_of_drawing(const int drawing_i) const
  {
    return drawing_i > drawing_index ? float(verts_num + intersection_verts_num) : 0.0f;
  }
  float index_offset_after_stroke() const
  {
    return float(verts_num);
  }
  /** And the stroke's own batch, whose vertices start at 0. */
  float index_offset_of_stroke() const
  {
    return float(first_vert);
  }
};

/** Null when no stroke is being drawn on the object, or it can't be split: the one batch. */
const GreasePencilStrokeSplit *DRW_cache_grease_pencil_stroke_split_get(const Scene *scene,
                                                                        Object *ob);
/** Frees the kept buffers of the original data \a grease_pencil_orig (no-op without any). */
void grease_pencil_stroke_cache_free(GreasePencil &grease_pencil_orig);
/** Counts one build of the whole object's buffers (for the tests). */
void grease_pencil_stroke_cache_count_whole_build();
/** For the tests: turn the split off or on (when \a enable is given), and how many times the
 * one batch, the kept buffers and the stroke's own were built. */
void DRW_cache_grease_pencil_stroke_split_debug(const bool *enable, int r_builds[3]);

}  // namespace blender::draw

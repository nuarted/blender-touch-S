/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit
 *
 * A native curve widget's link to Blender's data: the kit's #SKCurveView edits its own model;
 * a #CurveSource reads Blender's curve into that model and writes the model back. One source per
 * kind of curve data:
 * - #CurveProfile (`template_curveprofile`): Bevel's Custom profile (modifier and tool). Done.
 * - #CurveMapping (`template_curve_mapping`): a brush's falloff (`Brush.curve_distance_falloff`)
 *   first; the same source serves the RGB Curves and Vector Curves nodes, Hue Correct, the Color
 *   Management curves, modifiers' custom curves. It reads the active channel's points (Auto,
 *   Auto Clamped, Vector), `clipr`/`curr`, the extend flag, and writes back with
 *   `BKE_curvemapping_changed`.
 */

#pragma once

#include <memory>
#include <string>
#include <vector>

#include "RNA_types.hh"

@class SKCurveModel;

namespace blender::ed::sharit {

/** A point of Blender's curve as it was read, by the kit point's tag: Blender keeps a handle type
 * per handle, the kit one per point, so a write keeps both of an untouched point's types and its
 * handle locations (only a point whose type was changed in the canvas gets the new type on both
 * handles). */
struct CurveOrigin {
  float x = 0.0f, y = 0.0f;
  char h1 = 0, h2 = 0;
  float h1_loc[2] = {}, h2_loc[2] = {};
  int kit_type = 0; /* The type the kit was given (from h1). */
};

/** The model's state, copied on the main thread for the deferred write (the model may change
 * again before the queued edit runs). */
struct CurveSnapshot {
  struct Point {
    float x = 0.0f, y = 0.0f;
    int type = 0; /* SKCurveHandleType */
    float h1[2] = {}, h2[2] = {};
    bool selected = false;
    int tag = -1; /* Index into #origins, -1: a point the model made. */
  };
  std::vector<Point> points;
  std::vector<CurveOrigin> origins;
  int active = -1;
  int preset = 0;
  int extend = 0; /* SKCurveExtend (a mapping's). */
  bool clipping = false;
  float clip[4] = {0, 0, 1, 1}; /* xmin, ymin, xmax, ymax */
  float view[4] = {0, 0, 1, 1};
};

class CurveSource {
 public:
  virtual ~CurveSource() = default;
  /** The data is there (the pointer resolves to a curve). */
  virtual bool valid() const = 0;
  /** SKCurveKind. */
  virtual int kind() const = 0;
  /** Changes whenever Blender's data changes (to read it again after undo or another editor). */
  virtual std::string stamp() const = 0;
  /** Reads Blender's curve into the model; each point's tag indexes `r_origins`. */
  virtual void read(SKCurveModel *model, std::vector<CurveOrigin> *r_origins) const = 0;
  virtual void write(const CurveSnapshot &snapshot) = 0;
};

/** The source for a pointer property naming curve data (`custom_profile`), or null. */
std::unique_ptr<CurveSource> curve_source_for(const PointerRNA &owner, PropertyRNA *prop);

/** The model's state, for #CurveSource::write, with the origins its tags point at. */
CurveSnapshot curve_snapshot(SKCurveModel *model, const std::vector<CurveOrigin> &origins);

}  // namespace blender::ed::sharit

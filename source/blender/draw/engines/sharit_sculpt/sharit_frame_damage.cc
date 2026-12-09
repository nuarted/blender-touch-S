/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT's own frame, F3: see `sharit_frame_damage.hh`.
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cfloat>
#include <cstdlib>
#include <string>

#include "BLI_math_matrix.hh"
#include "BLI_math_vector.hh"

#include "DNA_object_types.h"

#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_sharit_damage.hh"

#include "sharit_frame_damage.hh"

#include "BLI_sharit_dev_switch.hh"

namespace blender::draw::sharit_frame {

/** Whole pixels around the projected box: the box is the geometry's, its pixels' coverage and
 * anti-aliasing reach a little further. */
static constexpr int margin_px = 2;

FrameDamage DamageTracker::update(const Object &ob_orig,
                                  const float4x4 &object_to_world,
                                  const float4x4 &persmat,
                                  const int2 &size,
                                  const uint64_t settings,
                                  const uint64_t draw_cache,
                                  const bool draw_all,
                                  const bool draw_positions,
                                  const std::optional<Bounds<float3>> &draw_bounds)
{
  const bke::sharit_damage::Damage sculpt = bke::sharit_damage::take(ob_orig);
  /* Sculpting's moved positions and the draw data's other changes, as one box. */
  std::optional<Bounds<float3>> bounds = sculpt.bounds;
  if (draw_bounds) {
    bounds = bounds ? Bounds<float3>{math::min(bounds->min, draw_bounds->min),
                                     math::max(bounds->max, draw_bounds->max)} :
                      *draw_bounds;
  }
  const bke::pbvh::Tree *tree = bke::object::pbvh_get(ob_orig);
  const int64_t tree_nodes = tree ? tree->nodes_num() : -1;

  FrameDamage result;
  result.full = true;
  const auto full = [&](const FullReason reason, const char *text) {
    result.reason = reason;
    result.full_reason = text;
  };
  if (!valid_) {
    full(FullReason::FirstFrame, "first frame");
  }
  else if (size != size_) {
    full(FullReason::Size, "size");
  }
  else if (persmat != persmat_) {
    full(FullReason::View, "view");
  }
  else if (settings != settings_) {
    full(FullReason::Settings, "settings");
  }
  else if (&ob_orig != object_) {
    full(FullReason::Object, "object");
  }
  else if (tree != tree_ || tree_nodes != tree_nodes_) {
    full(FullReason::Tree, "tree");
  }
  else if (draw_cache != draw_cache_) {
    full(FullReason::DrawData, "draw cache");
  }
  else if (draw_all) {
    full(FullReason::DrawData, "draw data (visibility or topology)");
  }
  else if (sculpt.full) {
    full(FullReason::Sculpt, "sculpt (full)");
  }
  else if (draw_positions && !sculpt.bounds) {
    full(FullReason::DrawData, "positions tagged without damage");
  }
  else if (!bounds) {
    result.full = false;
    result.reason = FullReason::None;
    result.full_reason = nullptr;
    result.none = true;
  }
  else {
    /* The box's corners in frame pixels (Y down, as the drawable's rows). A corner behind the
     * eye: the whole frame. */
    const float4x4 mat = persmat * object_to_world;
    const Bounds<float3> &b = *bounds;
    float2 min(FLT_MAX), max(-FLT_MAX);
    bool behind = false;
    for (int i = 0; i < 8; i++) {
      const float3 p((i & 1) ? b.max.x : b.min.x,
                     (i & 2) ? b.max.y : b.min.y,
                     (i & 4) ? b.max.z : b.min.z);
      const float4 h = mat * float4(p, 1.0f);
      if (h.w <= 1e-6f) {
        behind = true;
        break;
      }
      const float2 ndc = h.xy() / h.w;
      const float2 px((ndc.x * 0.5f + 0.5f) * size.x, (0.5f - ndc.y * 0.5f) * size.y);
      min = math::min(min, px);
      max = math::max(max, px);
    }
    if (behind) {
      full(FullReason::BehindEye, "damage behind the eye");
    }
    else {
      result.full = false;
      result.reason = FullReason::None;
      result.full_reason = nullptr;
      result.rect.xmin = std::clamp(int(std::floor(min.x)) - margin_px, 0, size.x);
      result.rect.ymin = std::clamp(int(std::floor(min.y)) - margin_px, 0, size.y);
      result.rect.xmax = std::clamp(int(std::ceil(max.x)) + margin_px, 0, size.x);
      result.rect.ymax = std::clamp(int(std::ceil(max.y)) + margin_px, 0, size.y);
      result.none = result.rect.xmin >= result.rect.xmax || result.rect.ymin >= result.rect.ymax;
    }
  }

  persmat_ = persmat;
  size_ = size;
  settings_ = settings;
  object_ = &ob_orig;
  tree_ = tree;
  tree_nodes_ = tree_nodes;
  draw_cache_ = draw_cache;
  valid_ = true;
  return result;
}

bool damage_log_enabled()
{
  return SHARIT_DEV_SWITCH("sharit_frame_damage_log_");
}

void damage_log(const FrameDamage &damage, const int2 &size, const char *plan)
{
  const char *home = getenv("HOME");
  if (home == nullptr) {
    return;
  }
  const std::string path = std::string(home) + "/Documents/sharit_damage.log";
  FILE *f = fopen(path.c_str(), "a");
  if (f == nullptr) {
    return;
  }
  fprintf(f, "%s | ", plan ? plan : "?");
  if (damage.full) {
    fprintf(f, "full %s\n", damage.full_reason ? damage.full_reason : "?");
  }
  else if (damage.none) {
    fprintf(f, "none\n");
  }
  else {
    const int w = damage.rect.xmax - damage.rect.xmin, h = damage.rect.ymax - damage.rect.ymin;
    fprintf(f,
            "rect %d %d %d %d (%dx%d, %.1f%%)\n",
            damage.rect.xmin,
            damage.rect.ymin,
            damage.rect.xmax,
            damage.rect.ymax,
            w,
            h,
            100.0 * double(w) * double(h) / std::max(1.0, double(size.x) * double(size.y)));
  }
  fclose(f);
}

}  // namespace blender::draw::sharit_frame

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include <atomic>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <mutex>

#include "BLI_time.hh"
#include "BLI_utildefines.hh"

#include "BLI_map.hh"
#include "BLI_math_matrix_types.hh"

#include "DNA_object_enums.h"
#include "DNA_userdef_types.h"
#include "DNA_view3d_types.h"

#include "DRW_render.hh"

#include "sharit_view_motion.hh"

#  include "BLI_sharit_dev_switch.hh"

namespace blender::draw {

namespace {

struct ViewState {
  float4x4 persmat;
  float4x4 viewmat;
  float4x4 winmat;
  double time = 0.0;
  bool moved = false;
};

/* Regions are drawn from the main thread; the mutex only guards against surprises. */
std::mutex &views_mutex()
{
  static std::mutex mutex;
  return mutex;
}

Map<const RegionView3D *, ViewState> &views()
{
  static Map<const RegionView3D *, ViewState> map;
  return map;
}

bool enabled()
{
#ifdef WITH_APPLE_CROSSPLATFORM
  if (SHARIT_DEV_SWITCH("view_motion_off_")) {
    return false;
  }
  if (U.interface_style.style == USER_INTERFACE_STYLE_NATIVE_IOS) {
    return true;
  }
  /* Touch (plan decision 33, step 3): only the frames of Sculpt Mode, where the sculpt mesh is
   * what a moved frame draws coarser. Every other mode keeps Blender's behavior. */
  if (U.interface_style.style == USER_INTERFACE_STYLE_TOUCH) {
    const DRWContext *draw_ctx = DRW_context_get();
    return draw_ctx != nullptr && (draw_ctx->object_mode & OB_MODE_SCULPT) != 0;
  }
  return false;
#else
  return false;
#endif
}

/** Development: `Documents/view_motion_log_<n>` "on" appends each moved frame to
 * `Documents/view_motion.log`: which matrix changed, by how much, and the time since the last
 * frame of the view. */
void log_moved(const RegionView3D *rv3d, const ViewState &old_state, const RegionView3D &now)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  if (!SHARIT_DEV_SWITCH("view_motion_log_")) {
    return;
  }
  const char *home = getenv("HOME");
  if (home == nullptr) {
    return;
  }
  char path[1024];
  snprintf(path, sizeof(path), "%s/Documents/view_motion.log", home);
  FILE *file = fopen(path, "a");
  if (file == nullptr) {
    return;
  }
  const auto max_diff = [](const float4x4 &a, const float4x4 &b) {
    float d = 0.0f;
    for (int i = 0; i < 4; i++) {
      for (int j = 0; j < 4; j++) {
        d = std::max(d, std::abs(a[i][j] - b[i][j]));
      }
    }
    return d;
  };
  const double t = BLI_time_now_seconds();
  fprintf(file,
          "%.3f moved rv3d %p: persmat %g viewmat %g winmat %g, %.1f ms since its last frame\n",
          t,
          static_cast<const void *>(rv3d),
          max_diff(old_state.persmat, float4x4(now.persmat)),
          max_diff(old_state.viewmat, float4x4(now.viewmat)),
          max_diff(old_state.winmat, float4x4(now.winmat)),
          (t - old_state.time) * 1000.0);
  fclose(file);
#else
  UNUSED_VARS(rv3d, old_state, now);
#endif
}

}  // namespace

static std::atomic<uint64_t> g_draw_count = 0;

uint64_t sharit_viewport_draw_count()
{
  return g_draw_count.load(std::memory_order_relaxed);
}

bool sharit_view_motion_frame_begin(const RegionView3D *rv3d)
{
  g_draw_count.fetch_add(1, std::memory_order_relaxed);
  if (rv3d == nullptr) {
    return false;
  }
  const float4x4 persmat(rv3d->persmat);
  std::lock_guard lock(views_mutex());
  Map<const RegionView3D *, ViewState> &map = views();
  /* A region drawn for the first time (or after many others) counts as still. */
  if (map.size() > 64 && !map.contains(rv3d)) {
    map.clear();
  }
  const double now = BLI_time_now_seconds();
  ViewState &state = map.lookup_or_add_cb(rv3d, [&]() {
    return ViewState{persmat, float4x4(rv3d->viewmat), float4x4(rv3d->winmat), now, false};
  });
  state.moved = enabled() && state.persmat != persmat;
  if (state.moved) {
    log_moved(rv3d, state, *rv3d);
  }
  state.persmat = persmat;
  state.viewmat = float4x4(rv3d->viewmat);
  state.winmat = float4x4(rv3d->winmat);
  state.time = now;
  return state.moved;
}

bool sharit_view_motion_moved(const RegionView3D *rv3d)
{
  if (rv3d == nullptr) {
    return false;
  }
  std::lock_guard lock(views_mutex());
  const ViewState *state = views().lookup_ptr(rv3d);
  return state && state->moved;
}

}  // namespace blender::draw

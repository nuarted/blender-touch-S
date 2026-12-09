/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT's own frame (F2): the state shared across the window manager, the draw manager and the
 * engine (see `sharit_frame.hh`).
 */

#include <algorithm>

#include "BLI_map.hh"
#include "BLI_time.hh"

#include "sharit_frame.hh"
#include "sharit_frame_overlay.hh"

namespace blender::draw::sharit_frame {

static gpu::Texture *g_target = nullptr;
/** The current frame's mesh wrote its depth to color attachment 2 (#depth_written). */
static bool g_depth_written = false;
static bool g_drawn = false;
static const char *g_engine_refusal = nullptr;
static bool g_bench = false;
static bool g_last_sharit = false;
static const char *g_last_reason = "no frame yet";
static int g_engine_frames = 0;
static int g_engine_msaa = 1;

void engine_frame_add(const int msaa_samples)
{
  g_engine_frames++;
  g_engine_msaa = std::max(g_engine_msaa, msaa_samples);
}

int engine_msaa_take()
{
  const int samples = g_engine_msaa;
  g_engine_msaa = 1;
  return samples;
}

int engine_frames_take()
{
  const int frames = g_engine_frames;
  g_engine_frames = 0;
  return frames;
}

static int g_kept_frames = 0;
static int g_partial_frames = 0;
static uint64_t g_other_path_epoch = 1;

void keep_frame_add(const bool partial)
{
  (partial ? g_partial_frames : g_kept_frames)++;
}

int kept_frames_take()
{
  const int frames = g_kept_frames;
  g_kept_frames = 0;
  return frames;
}

int partial_frames_take()
{
  const int frames = g_partial_frames;
  g_partial_frames = 0;
  return frames;
}

static double g_wake_time = -1.0;
static bool g_wake_armed = true;

bool wake_request()
{
  if (!g_wake_armed) {
    return false;
  }
  g_wake_armed = false;
  g_wake_time = BLI_time_now_seconds();
  return true;
}

void wake_rearm()
{
  g_wake_armed = true;
}

bool wake_take()
{
  const bool wake = g_wake_time >= 0.0 && BLI_time_now_seconds() - g_wake_time < 0.25;
  g_wake_time = -1.0;
  return wake;
}

struct RegionFrames {
  uint64_t epoch = 0;
  bool last_sharit = false;
};

static Map<const ARegion *, RegionFrames> &region_frames()
{
  static Map<const ARegion *, RegionFrames> frames;
  return frames;
}

static uint64_t g_region_epoch = 0;

void region_frame_drawn(const ARegion *region, const bool sharit)
{
  if (region == nullptr) {
    return;
  }
  if (!sharit) {
    /* Blender's path: only a region SHARiT's frame drew before has an entry to update. */
    if (RegionFrames *frames = region_frames().lookup_ptr(region)) {
      frames->last_sharit = false;
    }
    return;
  }
  RegionFrames &frames = region_frames().lookup_or_add_default(region);
  frames.epoch = ++g_region_epoch;
  frames.last_sharit = true;
}

uint64_t region_frame_epoch(const ARegion *region)
{
  const RegionFrames *frames = region_frames().lookup_ptr(region);
  return frames ? frames->epoch : 0;
}

bool region_last_frame_sharit(const ARegion *region)
{
  const RegionFrames *frames = region_frames().lookup_ptr(region);
  return frames && frames->last_sharit;
}

void other_path_frame()
{
  g_other_path_epoch++;
}

uint64_t other_path_epoch()
{
  return g_other_path_epoch;
}

void target_set(gpu::Texture *target)
{
  g_target = target;
  g_drawn = false;
  g_engine_refusal = nullptr;
  g_depth_written = false;
}

void engine_refusal_set(const char *reason)
{
  g_engine_refusal = reason;
}

const char *engine_refusal_get()
{
  return g_engine_refusal;
}

gpu::Texture *target_get()
{
  return g_target;
}

void drawn_set()
{
  g_drawn = true;
}

bool drawn_get()
{
  return g_drawn;
}

void bench_set(const bool on)
{
  g_bench = on;
}

bool bench_get()
{
  return g_bench;
}

void last_frame_set(const bool sharit, const char *fallback_reason)
{
  g_last_sharit = sharit;
  g_last_reason = sharit ? "" : (fallback_reason ? fallback_reason : "");
}

bool last_frame_sharit()
{
  return g_last_sharit;
}

const char *last_frame_reason()
{
  return g_last_reason;
}

/* Blender's paint cursors, drawn in the frame (set by the window manager). */
static PaintCursorDrawFn g_paint_cursor_draw = nullptr;

void paint_cursor_draw_set(const PaintCursorDrawFn fn)
{
  g_paint_cursor_draw = fn;
}

PaintCursorDrawFn paint_cursor_draw_get()
{
  return g_paint_cursor_draw;
}

/* Before the frame's pass (set by the window manager). */
static PaintCursorDrawFn g_pre_pass_draw = nullptr;

void pre_pass_draw_set(const PaintCursorDrawFn fn)
{
  g_pre_pass_draw = fn;
}

PaintCursorDrawFn pre_pass_draw_get()
{
  return g_pre_pass_draw;
}

/* The region SHARiT's frame draws. */
static const ARegion *g_region = nullptr;

void region_set(const ARegion *region)
{
  g_region = region;
}

bool is_drawing(const ARegion *region)
{
  return region != nullptr && region == g_region && g_target != nullptr;
}

/* The paint cursor's depth request, and whether the current frame wrote the depth. */
static bool g_depth_wanted = false;

void depth_wanted_set(const bool wanted)
{
  g_depth_wanted = wanted;
}

bool depth_wanted_take()
{
  const bool wanted = g_depth_wanted;
  g_depth_wanted = false;
  return wanted;
}

void depth_written_set(const bool written)
{
  g_depth_written = written;
}

bool depth_written()
{
  return g_depth_written && g_target != nullptr;
}

/* The overlay layer's hook (`sharit_frame_overlay.hh`). */
static OverlayDrawFn g_overlay_draw = nullptr;

void overlay_draw_set(const OverlayDrawFn fn)
{
  g_overlay_draw = fn;
}

OverlayDrawFn overlay_draw_get()
{
  return g_overlay_draw;
}

}  // namespace blender::draw::sharit_frame

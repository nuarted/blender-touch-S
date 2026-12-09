/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup bke
 *
 * SHARiT (development): a stage timer for one operation at a time on the main thread, so the
 * operation's own code and the functions it calls can each add their stages to one log line.
 * The operation calls #begin (with whether its switch is on), the code on its way calls #lap,
 * the operation calls #end, which writes "<what>, ms: <stage> <ms> ..." to the sculpt debug log
 * (`Documents/sculpt_verify.log`, #bke::pbvh::sculpt_debug_log). Off (no #begin, or begun off):
 * every call returns at once.
 *
 * Used by Voxel Remesh (`object_remesh.cc`, `mesh_remesh_voxel.cc`; switch `remesh_time_log_`).
 */

#pragma once

#include <cstddef>
#include <cstdio>

#include "BKE_paint_bvh.hh"
#include "BLI_time.hh"

namespace blender::bke::sharit_stage_log {

struct State {
  bool on = false;
  double last = 0.0;
  char line[512] = "";
  size_t used = 0;
};

inline State &state()
{
  static State state;
  return state;
}

inline void begin(const bool on)
{
  State &s = state();
  s.on = on;
  s.used = 0;
  s.line[0] = '\0';
  s.last = on ? BLI_time_now_seconds() : 0.0;
}

/** The time since the last #lap (or #begin) as stage `name`. */
inline void lap(const char *name)
{
  State &s = state();
  if (!s.on) {
    return;
  }
  const double now = BLI_time_now_seconds();
  if (s.used < sizeof(s.line)) {
    const int n = snprintf(
        s.line + s.used, sizeof(s.line) - s.used, " %s %.3f", name, (now - s.last) * 1e3);
    s.used += n > 0 ? size_t(n) : 0;
  }
  s.last = BLI_time_now_seconds();
}

inline void end(const char *what)
{
  State &s = state();
  if (!s.on) {
    return;
  }
  char text[600];
  snprintf(text, sizeof(text), "%s, ms:%s", what, s.line);
  pbvh::sculpt_debug_log(text);
  s.on = false;
}

}  // namespace blender::bke::sharit_stage_log

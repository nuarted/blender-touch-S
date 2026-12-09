/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT crash hunt diagnostic (see `GPU_sharit_free_check.hh`).
 */

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>

#include "BLI_set.hh"
#include "BLI_system.hh"
#include "BLI_threads.hh"

#include "GPU_batch.hh"
#include "GPU_sharit_free_check.hh"

namespace blender {

static std::mutex &check_mutex()
{
  static std::mutex mutex;
  return mutex;
}

static Set<const void *> &recorded()
{
  static Set<const void *> set;
  return set;
}

static bool in_frame = false;
static int frame_number = 0;
static int reports = 0;

bool GPU_sharit_free_check_enabled()
{
  static const bool enabled = [] {
    const char *value = getenv("SHARIT_FREE_CHECK");
    const bool on = value && value[0] == '1';
    if (on) {
      printf("[freecheck] on\n");
      fflush(stdout);
    }
    return on;
  }();
  return enabled;
}

void GPU_sharit_free_check_frame_begin()
{
  if (!GPU_sharit_free_check_enabled()) {
    return;
  }
  std::scoped_lock lock(check_mutex());
  recorded().clear();
  in_frame = true;
  frame_number++;
}

void GPU_sharit_free_check_frame_end()
{
  if (!GPU_sharit_free_check_enabled()) {
    return;
  }
  std::scoped_lock lock(check_mutex());
  recorded().clear();
  in_frame = false;
}

void GPU_sharit_free_check_record(const gpu::Batch *batch)
{
  if (batch == nullptr || !GPU_sharit_free_check_enabled()) {
    return;
  }
  std::scoped_lock lock(check_mutex());
  if (!in_frame) {
    return;
  }
  recorded().add(batch);
  for (int v = 0; v < GPU_BATCH_VBO_MAX_LEN; v++) {
    if (batch->verts[v]) {
      recorded().add(batch->verts[v]);
    }
  }
  if (batch->elem) {
    recorded().add(batch->elem);
  }
}

void GPU_sharit_free_check_record_ptr(const void *ptr)
{
  if (ptr == nullptr || !GPU_sharit_free_check_enabled()) {
    return;
  }
  std::scoped_lock lock(check_mutex());
  if (in_frame) {
    recorded().add(ptr);
  }
}

void GPU_sharit_free_check_freed(const void *ptr, const char *what)
{
  if (ptr == nullptr || !GPU_sharit_free_check_enabled()) {
    return;
  }
  const bool off_main = !BLI_thread_is_main();
  bool was_recorded = false;
  {
    std::scoped_lock lock(check_mutex());
    if (in_frame && recorded().contains(ptr)) {
      was_recorded = true;
      recorded().remove(ptr);
    }
  }
  if (!was_recorded && !off_main) {
    return;
  }
  /* Keep the console readable: the first reports carry a backtrace, later ones a line. */
  const int n = reports++;
  printf("[freecheck] %s %p freed %s (frame %d, report %d)\n",
         what,
         ptr,
         was_recorded ? "after being recorded for this frame's draw" : "off the main thread",
         frame_number,
         n);
  if (n < 40) {
    BLI_system_backtrace(stdout);
  }
  fflush(stdout);
}

}  // namespace blender

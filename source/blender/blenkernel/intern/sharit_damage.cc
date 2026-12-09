/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup bke
 *
 * SHARiT (F3): see `BKE_sharit_damage.hh`.
 */

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <mutex>

#include "BLI_enumerable_thread_specific.hh"
#include "BLI_map.hh"
#include "BLI_math_vector.hh"

#include "BKE_paint_bvh.hh"
#include "BKE_sharit_damage.hh"

namespace blender::bke::sharit_damage {

namespace {

struct Store {
  std::mutex mutex;
  Map<const Object *, Damage> damage;
  /** #debug_take's. */
  Map<const Object *, Damage> debug;
};

Store &store()
{
  static Store s;
  return s;
}

/** A #Scope's state: what #add_current adds to, per thread, until the scope ends. (Was one locked
 * add per node bounds update: two global mutexes per node, from every thread, inside strokes and
 * undo; 2-3 ms of a 5.24M undo.) */
struct ScopeState {
  const Object *object;
  ScopeState *previous;
  threading::EnumerableThreadSpecific<Bounds<float3>> local{
      []() { return Bounds<float3>(float3(1.0f), float3(-1.0f)); }};
};

std::atomic<ScopeState *> g_current = nullptr;

Bounds<float3> merged(const Bounds<float3> &a, const Bounds<float3> &b)
{
  return Bounds<float3>{math::min(a.min, b.min), math::max(a.max, b.max)};
}

}  // namespace

void add(const Object &object, const Bounds<float3> &object_space)
{
  if (!is_valid(object_space)) {
    return;
  }
  const bool debug = pbvh::sculpt_debug_verify();
  Store &s = store();
  std::lock_guard lock(s.mutex);
  for (Map<const Object *, Damage> *map : {&s.damage, &s.debug}) {
    if (map == &s.debug && !debug) {
      break;
    }
    Damage &damage = map->lookup_or_add_default(&object);
    if (!damage.full) {
      damage.bounds = damage.bounds ? merged(*damage.bounds, object_space) : object_space;
    }
  }
}

void add_full(const Object &object)
{
  const bool debug = pbvh::sculpt_debug_verify();
  Store &s = store();
  std::lock_guard lock(s.mutex);
  for (Map<const Object *, Damage> *map : {&s.damage, &s.debug}) {
    if (map == &s.debug && !debug) {
      break;
    }
    Damage &damage = map->lookup_or_add_default(&object);
    damage.full = true;
    damage.bounds.reset();
  }
}

Damage take(const Object &object)
{
  Store &s = store();
  std::lock_guard lock(s.mutex);
  return s.damage.pop_default(&object, Damage());
}

Damage debug_take(const Object &object)
{
  Store &s = store();
  std::lock_guard lock(s.mutex);
  return s.debug.pop_default(&object, Damage());
}

Scope::Scope(const Object &object)
{
  ScopeState *state = new ScopeState{&object, nullptr};
  state->previous = g_current.exchange(state);
  state_ = state;
}

Scope::~Scope()
{
  ScopeState *state = static_cast<ScopeState *>(state_);
  g_current.store(state->previous);
  std::optional<Bounds<float3>> all;
  for (const Bounds<float3> &box : state->local) {
    if (is_valid(box)) {
      all = all ? merged(*all, box) : box;
    }
  }
  if (all) {
    add(*state->object, *all);
  }
  delete state;
}

void add_current(const Bounds<float3> &object_space)
{
  ScopeState *state = g_current.load();
  if (state == nullptr || !is_valid(object_space)) {
    return;
  }
  Bounds<float3> &box = state->local.local();
  box = is_valid(box) ? merged(box, object_space) : object_space;
}

Bounds<float3> moved_box(const Bounds<float3> &old_bounds, const Bounds<float3> &new_bounds)
{
  const bool has_old = is_valid(old_bounds);
  const bool has_new = is_valid(new_bounds);
  if (!has_old && !has_new) {
    return Bounds<float3>{float3(1.0f), float3(-1.0f)};
  }
  const Bounds<float3> box = !has_old ? new_bounds :
                             !has_new ? old_bounds :
                                        merged(old_bounds, new_bounds);
  float extent = 0.0f;
  for (const Bounds<float3> *b : {&old_bounds, &new_bounds}) {
    if (is_valid(*b)) {
      const float3 size = b->max - b->min;
      extent = std::max({extent, size.x, size.y, size.z});
    }
  }
  return Bounds<float3>{box.min - float3(extent), box.max + float3(extent)};
}

Bounds<float3> moved_box_mesh(const Bounds<float3> &old_bounds,
                              const Bounds<float3> &new_bounds,
                              const int64_t verts_num)
{
  const bool has_old = is_valid(old_bounds);
  const bool has_new = is_valid(new_bounds);
  if (!has_old && !has_new) {
    return Bounds<float3>{float3(1.0f), float3(-1.0f)};
  }
  const Bounds<float3> box = !has_old ? new_bounds :
                             !has_new ? old_bounds :
                                        merged(old_bounds, new_bounds);
  float extent = 0.0f;
  for (const Bounds<float3> *b : {&old_bounds, &new_bounds}) {
    if (is_valid(*b)) {
      const float3 size = b->max - b->min;
      extent = std::max({extent, size.x, size.y, size.z});
    }
  }
  const float spacing = extent / float(std::sqrt(double(std::max<int64_t>(verts_num, 1))));
  const float pad = 4.0f * spacing;
  return Bounds<float3>{box.min - float3(pad), box.max + float3(pad)};
}

void debug_log(const Object &object, const char *what)
{
  if (!pbvh::sculpt_debug_verify()) {
    return;
  }
  const Damage damage = debug_take(object);
  char line[256];
  if (damage.bounds) {
    const Bounds<float3> &b = *damage.bounds;
    snprintf(line,
             sizeof(line),
             "%s: full %d box %.6g %.6g %.6g %.6g %.6g %.6g",
             what,
             int(damage.full),
             b.min.x,
             b.min.y,
             b.min.z,
             b.max.x,
             b.max.y,
             b.max.z);
  }
  else {
    snprintf(line, sizeof(line), "%s: full %d none", what, int(damage.full));
  }
  pbvh::sculpt_debug_log(line);
}

}  // namespace blender::bke::sharit_damage

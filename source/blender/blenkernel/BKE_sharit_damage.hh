/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#pragma once

/** \file
 * \ingroup bke
 *
 * SHARiT (F3, "Redraw only what changed" in `SHARiT_IOS_PLAN.md`): what sculpting changed in an
 * object since SHARiT's frame last looked, in object space. The frame takes it once per object
 * at its start (#take) and redraws only that part of the screen; everything else stays from the
 * last frame.
 *
 * What goes in:
 * - Multires position moves, tile by tile: each moved tile's old and new bounds, widened by its
 *   own extent (its neighbors' normals change too). Nodes made again whole give their old and
 *   new bounds. (From the node bounds updates, inside a #Scope.)
 * - Each queued GPU dab, when it is queued: its sphere, widened by a tile, so a frame drawn while
 *   it runs (the frame doesn't wait for it) still covers it. Its tiles come again when the queue
 *   drains.
 * - Dense mesh position moves, node by node (#moved_box_mesh): each re-bounded node's old and new
 *   bounds (they hold all of its faces), widened by a few vertex spacings (vertex normals one
 *   ring further out change too). From #bke::pbvh::update_node_bounds_mesh inside a #Scope (CPU
 *   brushes, undo and redo), and from the GPU's node bounds when a dense GPU dab lands.
 * - Each queued dense GPU dab, when it is queued: its nodes' bounds widened by the brush's reach.
 * - Full damage (#add_full) for what changes too much to bound cheaply: mesh filters, Mask Fill,
 *   Filter and Init, whole-mesh undo and redo.
 *
 * Not here (the frame handles them itself): view and setting changes, a new tree (multires level,
 * remesh, dyntopo), and edits it sees from the nodes' draw data (masks, face sets).
 *
 * One box per object: it can't grow, and nothing has to read it.
 */

#include <cstdint>
#include <optional>

#include "BLI_bounds_types.hh"
#include "BLI_math_vector_types.hh"

struct Object;

namespace blender::bke::sharit_damage {

struct Damage {
  /** Redraw the whole object. */
  bool full = false;
  /** Object space; none: nothing to redraw (or #full). */
  std::optional<Bounds<float3>> bounds;
};

/** Any thread. */
void add(const Object &object, const Bounds<float3> &object_space);
/** Any thread. */
void add_full(const Object &object);
/** What was added since the last call, cleared. Main thread (the frame's start). */
Damage take(const Object &object);

/**
 * Main thread, around node bounds updates (which don't know their object): while it lives,
 * #add_current adds to `object`, from any thread of work started inside it. Scopes nest.
 */
class Scope {
  /** This scope's state (object, the enclosing scope, the per-thread boxes). */
  void *state_;

 public:
  explicit Scope(const Object &object);
  ~Scope();
  Scope(const Scope &) = delete;
  Scope &operator=(const Scope &) = delete;
};

/** Adds to the innermost #Scope's object; nothing outside one. Any thread. Without locks: each
 * thread unions into its own box, and the scope adds the union of them all once, when it ends. */
void add_current(const Bounds<float3> &object_space);

/** A moved tile's (or node's) damage: its old and new bounds, widened by the larger one's extent.
 * An empty (inverted) side is left out; both empty: an inverted box. */
Bounds<float3> moved_box(const Bounds<float3> &old_bounds, const Bounds<float3> &new_bounds);

/**
 * A dense mesh node's damage: its old and new bounds, widened by four vertex spacings (estimated
 * as the larger box's longest side over the square root of \a verts_num), so the faces around
 * vertices whose normals changed are inside. An empty (inverted) side is left out; both empty:
 * an inverted box.
 */
Bounds<float3> moved_box_mesh(const Bounds<float3> &old_bounds,
                              const Bounds<float3> &new_bounds,
                              int64_t verts_num);

/**
 * Development (`sculpt_verify_` on): every add also goes in a second union per object that #take
 * doesn't clear; this takes and clears that one. (The stroke's end logs it, for the tests.)
 */
Damage debug_take(const Object &object);

/** Development (`sculpt_verify_` on): #debug_take, logged as "<what>: full .. box .." (or none)
 * to `sculpt_verify.log`. */
void debug_log(const Object &object, const char *what);

/** Whether a box holds anything (min <= max on every axis). */
inline bool is_valid(const Bounds<float3> &bounds)
{
  return bounds.min.x <= bounds.max.x && bounds.min.y <= bounds.max.y &&
         bounds.min.z <= bounds.max.z;
}

}  // namespace blender::bke::sharit_damage

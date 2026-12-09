/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup bke
 *
 * SHARiT: see `BKE_sharit_preset_bounds.hh`.
 */

#include "BKE_sharit_preset_bounds.hh"

namespace blender::bke::pbvh::sharit_preset {

namespace {
struct Presets {
  const Tree *tree = nullptr;
  Map<int, Bounds<float3>> bounds;
};
Presets &presets()
{
  static Presets p;
  return p;
}
}  // namespace

void set(const Tree &tree, Map<int, Bounds<float3>> &&bounds)
{
  Presets &p = presets();
  p.tree = &tree;
  p.bounds = std::move(bounds);
}

const Bounds<float3> *find(const Tree &tree, const int node)
{
  const Presets &p = presets();
  if (p.tree != &tree) {
    return nullptr;
  }
  return p.bounds.lookup_ptr(node);
}

void clear()
{
  Presets &p = presets();
  p.tree = nullptr;
  p.bounds.clear();
}

bool any(const Tree &tree)
{
  const Presets &p = presets();
  return p.tree == &tree && !p.bounds.is_empty();
}

}  // namespace blender::bke::pbvh::sharit_preset

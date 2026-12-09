/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT sculpt renderer (plan section S): a matcap-only engine for Sculpt Mode in SHARiT's
 * interface. One pass draws every mesh with the matcap; there is no G-buffer and no deferred
 * pass. Anything it doesn't draw falls back to Workbench (#engine_wanted), and Classic always
 * uses Workbench.
 */

#pragma once

#include "DRW_render.hh"

namespace blender::bke::pbvh {
enum class Type;
}

namespace blender::draw::sharit_sculpt {

struct Engine : public DrawEngine::Pointer {
  DrawEngine *create_instance() final;

  static void free_static();
};

/**
 * Whether this view is drawn by the sculpt renderer instead of Workbench: SHARiT's interface,
 * Sculpt Mode, Solid shading with a matcap, and nothing in the view or the scene that only
 * Workbench draws (the fallback conditions, plan phase S5, all live here).
 */
bool engine_wanted(const DRWContext &draw_ctx);

/* #engine_refusal_for_view (the decision outside a draw) is declared in `sharit_frame.hh`. */

/**
 * Whether this renderer draws the sculpted object's mask and face-set tints itself (plan phase
 * S2), so the Overlay engine leaves out its `SculptMaskAndFaceSet` pass for it: the renderer is
 * in use for this view and the object is drawn from a sculpt tree of this \a type (dense meshes
 * and multires; dynamic topology keeps the overlay).
 */
bool tints_in_engine(const DRWContext &draw_ctx, bke::pbvh::Type type);

}  // namespace blender::draw::sharit_sculpt

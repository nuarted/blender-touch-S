/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 *
 * -=S=- (12-09): EEVEE is left out of a viewport frame in which it would draw nothing but a
 * plain background.
 *
 * A scene of Grease Pencil alone (the 2D Animation template) opens in Material Preview: every
 * frame of a stroke ran EEVEE's whole frame (its sync, its passes, its film, its samples started
 * again by every change) to fill the view with the world's one colour, before the Grease Pencil
 * engine drew the strokes over it (`notes/gp-present-path-1209.md`). Here the view is cleared to
 * that colour instead and EEVEE is not used; with nothing using it, the draw manager frees
 * EEVEE's data for that view, as it does for any engine a view stops using.
 *
 * EEVEE is left out only when ALL of this holds (anything else: EEVEE runs as in Blender):
 * - a draw of a 3D view for the screen (not a viewport render, an offscreen draw or XR), in
 *   Material Preview or Rendered, the scene's engine EEVEE, no debug value set;
 * - the view shows the scene's world (not the studio light's), the view layer's environment is
 *   on and has no world override, and the world's nodes are one Background node, its colour and
 *   strength not linked, into the output's Surface, nothing into its Volume; the colour times
 *   the strength is finite and not negative;
 * - nothing EEVEE draws is among the objects the scene's evaluation holds: no mesh, curve,
 *   surface or text, metaball, hair curves, point cloud, volume or light probe object, and no
 *   object with a Geometry Nodes modifier (which can make a mesh out of a Grease Pencil object).
 *   Hidden ones count too, the rule does not look at visibility; an object disabled in viewports
 *   is not evaluated at all and does not count;
 * - the view shows the combined render pass, the viewport's compositor is off, the HDRI preview
 *   overlay is off, no render border is set, and in camera view the camera's depth of field is
 *   off.
 * Lights are no reason: with nothing to light EEVEE draws nothing for them, and the Grease
 * Pencil engine reads the lights by itself.
 *
 * What the view is cleared to is what EEVEE's film shows for such a world once its samples are
 * done: the Background node's colour times its strength, each channel as the half float at or
 * below it (what the GPU keeps when EEVEE's world shader writes it), with alpha 1; or
 * transparent black when the film is transparent. The tests compare the pictures pixel for
 * pixel over a row of colours. (While its samples are still coming EEVEE's own value can sit one
 * half-float step off in a channel; nothing here follows that.)
 *
 * Switch: `gp_eevee_left_out` (default on; `_sharit_frame.gp_switch`). Also off by the bench
 * builds' development switch `eevee_left_out_off_`. Counts for the tests:
 * `_sharit_frame.gp_counters("gp_eevee_left_out.")` gives `.left`, `.ran` and `.why` (the
 * reason the last frame that ran EEVEE did).
 */

#pragma once

struct DRWContext;

namespace blender::draw::sharit_eevee {

/**
 * Whether EEVEE is left out of this draw. \a r_clear_color (may be null) is what the view's
 * colour is cleared to in its place, scene linear.
 * \param count: this is the frame's deciding call (for the tests' counts).
 */
bool viewport_left_out(const DRWContext &draw_ctx, float r_clear_color[4], bool count);

}  // namespace blender::draw::sharit_eevee

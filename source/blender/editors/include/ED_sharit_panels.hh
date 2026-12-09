/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's own panel system (decision 15), behind a per-region switch: when it is on for a
 * region, Blender lays out no panels there and SHARiT's native panels, bound to the same RNA
 * properties and operators, are shown over the region instead. Nothing of Blender's panel
 * system is removed; turning the switch off brings Blender's panels back.
 *
 * The switch for the prototype: `Documents/sharit_panels_<n>` holding "on" (newest wins), for
 * the Object tab of the Properties editor.
 *
 * iOS only; every hook into Blender's files is under `WITH_APPLE_CROSSPLATFORM`.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
struct PointerRNA;
struct PropertyRNA;
}  // namespace blender

namespace blender::ed::sharit {

/**
 * Called first in the Properties editor's main-region layout. Returns true when SHARiT shows
 * this region's current tab natively; Blender then lays out no panels for it.
 */
bool properties_region_layout(const bContext *C, ARegion *region);

/**
 * Called first in the Outliner's main-region draw. Returns true when SHARiT's native Outliner
 * shows this region (switch `Documents/sharit_outliner_<n>`, View Layer mode); Blender has then
 * built the tree and synced selection, and draws nothing.
 */
bool outliner_region_draw(const bContext *C, ARegion *region);

/**
 * Called once per main-loop iteration with a valid context: runs the edits native controls
 * queued (values, operators), refreshes native panels whose data changed, and hides those whose
 * region went away.
 */
void main_loop_tick(bContext *C);

/** Animation state bits returned with the override (as `prop_state`). */
enum {
  ACTIVE_PROPERTY_ANIMATED = 1 << 0,
  ACTIVE_PROPERTY_KEYED = 1 << 1,
  ACTIVE_PROPERTY_DRIVEN = 1 << 2,
};

/**
 * The one hook into Blender's button handling (decision 15): while SHARiT runs one of
 * Blender's property operators for a row (keyframes, drivers, copy data path, reset to
 * default, copy to selected), Blender's "active button" lookup returns that row's property.
 */
bool active_property_override(PointerRNA *r_ptr,
                              PropertyRNA **r_prop,
                              int *r_index,
                              int *r_state);

}  // namespace blender::ed::sharit

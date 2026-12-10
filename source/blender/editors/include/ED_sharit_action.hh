/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * The native Dope Sheet and Timeline for Touch (style 1): `editors/sharit/sharit_action_editor.mm`.
 */

#pragma once

namespace blender {
struct ARegion;
struct Scene;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit {

/**
 * Called first in `action_main_region_draw`. True when the native canvas drew the region (the
 * callback returns without Blender's drawing); false when Blender draws as always (not Touch, the
 * development switch `sharit_timeline_native_off_` on, or one of Blender's popups over the canvas).
 */
bool action_region_draw(const bContext *C, ARegion *region);

/**
 * Called first in `action_main_region_draw_overlay`. True when the native canvas covers the region
 * (it draws the overlay's content itself); false when Blender's overlay draws as always.
 */
bool action_region_overlay_covered(const bContext *C, ARegion *region);

/**
 * Called first in `action_channel_region_draw`. True when the native list shows over the region;
 * false when Blender draws as always.
 */
bool action_channels_region_draw(const bContext *C, ARegion *region);

/**
 * Called first in `graph_main_region_draw` (the Graph Editor and the Drivers editor). True when the
 * native canvas drew the region; false when Blender draws as always (`sharit_graph_native_off_`).
 */
bool graph_region_draw(const bContext *C, ARegion *region);

/** Called first in `graph_main_region_draw_overlay`: true when the native canvas covers the region. */
bool graph_region_overlay_covered(const bContext *C, ARegion *region);

/** Called first in `nla_main_region_draw`: true when the native canvas drew the region
 * (`sharit_nla_native_off_` brings Blender's drawing back). */
bool nla_region_draw(const bContext *C, ARegion *region);

/** Called first in `nla_main_region_draw_overlay`: true when the native canvas covers the region. */
bool nla_region_overlay_covered(const bContext *C, ARegion *region);

/** Called first in `nla_track_region_draw`: true when the native track list shows over the region. */
bool nla_tracks_region_draw(const bContext *C, ARegion *region);
/** Called first in `graph_channel_region_draw`: true when the native channel list shows over the
 * Graph Editor's (or Drivers') channels region. */
bool graph_channels_region_draw(const bContext *C, ARegion *region);

/**
 * What Blender's left drag would take hold of in the main region, for the canvases' input rows
 * (F4 step 3, piece c). Each is defined at the end of the editor's own select file, where the
 * pick is static, and calls the pick of that editor's box select "tweak" test, with Blender's own
 * reach: `action_select.cc` (`actkeys_is_key_at_position`), `graph_select.cc`
 * (`find_nearest_fcurve_vert`), `nla_select.cc` (`nlaedit_strip_at_region_position`). They read;
 * nothing is selected or changed. `mval` is in the region's pixels; the context's area and region
 * are the editor's.
 */
bool action_key_at(bContext *C, const int mval[2]);
bool graph_key_at(bContext *C, const int mval[2]);
bool nla_strip_at(bContext *C, const int mval[2]);

#ifdef WITH_GHOST_ANDROID
/** Android: the current frame's line down an animation editor's main region, in place of the
 * scrub's (`sharit_android_strip.cc`). */
void anim_playhead_draw(const ARegion *region, const Scene *scene);
/** Android: the Video Sequencer's channels as a native list (`sharit_android_channels.cc`);
 * false when Blender draws them. */
bool seq_channels_region_draw_android(const bContext *C, ARegion *region);
#endif

}  // namespace blender::ed::sharit

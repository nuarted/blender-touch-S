/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Video Sequencer timeline (Touch). Called from the timeline region's draw in
 * `space_sequencer.cc`.
 */

#pragma once

namespace blender {
struct ARegion;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit {

/** Whether the native timeline draws `region` (Touch, the timeline region). When it
 * stops doing so, its canvas host is removed once and Blender draws the region again. */
bool seq_region_native(const bContext *C, const ARegion *region);
/** The canvas host draws the region; false when it refuses it (Blender draws it then). */
bool seq_region_draw(const bContext *C, ARegion *region);
/** The same for the channels region (the native channels column): native together with the
 * timeline; when either region is not, both hosts go. */
bool seq_channels_native(const bContext *C, const ARegion *region);
bool seq_channels_draw(const bContext *C, ARegion *region);
/** Registers the Sequencer's header, popover and Tool tab descriptions (startup, from
 * `ED_spacetype_sequencer`). */
void seq_descriptions_register();
/** The same for the preview region (S3: Blender's picture on the canvas host, the controls native):
 * native together with the timeline and the channels. */
bool seq_preview_native(const bContext *C, const ARegion *region);
bool seq_preview_draw(const bContext *C, ARegion *region);

}  // namespace blender::ed::sharit

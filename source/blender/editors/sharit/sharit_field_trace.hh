/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Fault finding, to go when the fault is closed: the user's iPad test of 12-01, "the first drag on
 * Radius does nothing until Strength was changed once", which the Mac bench does not show.
 *
 * What the brush's Radius / Size and Strength fields (the header's and the Tool tab's) did with
 * each touch is kept as the last few hundred lines and written to `sharit_field_trace.txt` in the
 * app's Documents: a touch that came or was refused and why, the owner and range the field held,
 * the values sent, what the door did with them and what Blender held afterwards. Always on; a
 * few lines per touch.
 */

#pragma once

#ifdef __OBJC__
@class SKNumberField;
@class UITouch;
#endif

namespace blender::ed::sharit {
struct Binding;
}

namespace blender::ed::sharit::field_trace {

/** One line (a time is put before it). */
void line(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

/** Whether a row bound to this is one of the brush's size or strength settings. */
bool is_brush_setting(const Binding &binding);
/** "UnifiedPaintSettings.size [1..10000, soft 1..1000] = 100": the owner, range and value now. */
const char *describe(const Binding &binding);

#ifdef __OBJC__
/** The field reports its touches under `who` ("header Radius", "tool tab Size"). */
void watch(SKNumberField *field, const char *who);
/** A touch began in a native window: written when it is on or beside a watched field (what it
 * hit, so a view lying over the field shows). */
void touch_began(UITouch *touch);
#endif

}  // namespace blender::ed::sharit::field_trace

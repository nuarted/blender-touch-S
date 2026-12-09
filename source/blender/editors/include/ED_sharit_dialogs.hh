/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT (Touch): Blender's operator dialogs asked natively (`sharit_dialogs.mm`). Blender keeps
 * the logic and the return path; iPadOS draws.
 */

#pragma once

#include <functional>

namespace blender {
struct bContext;

namespace ed::sharit {

/**
 * An operator's confirmation (`WM_operator_confirm_ex`) asked natively in Touch: an action sheet
 * where the action was started when there is no message ("Delete selected objects?"), an alert
 * when there is one.
 *
 * \param destructive_icon: Blender's warning or error icon (the confirming button is drawn as
 * one that destroys data; so are Delete, Remove and the like by name).
 * \param done: runs exactly once, in Blender's main loop, with the answer, in the window, area
 * and region that are in `C` now. When they are gone by then (a file load, an interface switch)
 * the answer is no. A tap outside, the app going to the background and a file load answer no.
 * \return false when nothing is shown (another interface than Touch, no window to ask in, a
 * question up already, or the checks' switch `Documents/confirm_native_off_<n>`): Blender's own
 * popup asks then, and `done` is never run.
 */
bool operator_confirm_native(bContext *C,
                             const char *title,
                             const char *message,
                             const char *confirm_text,
                             bool destructive_icon,
                             bool cancel_default,
                             std::function<void(bContext *C, bool ok)> done);

/**
 * The splash screen (`WM_OT_splash`) as a native welcome sheet in Touch: New File, Choose a
 * Template, the recent files, Open and Recover Last Session; each runs Blender's own operator
 * in the main window. At launch it comes after "Recover Unsaved Work?", never with it.
 *
 * \return false when Blender's splash is to be shown (another interface than Touch, no window,
 * or the checks' switch `Documents/welcome_native_off_<n>`).
 */
bool splash_native(bContext *C);

}  // namespace ed::sharit
}  // namespace blender

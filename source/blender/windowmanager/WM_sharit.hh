/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * SHARiT's control kit inside Blender (iOS only): one setup for every native screen.
 */

#pragma once

namespace blender {

/**
 * Sets the kit up once for the app: Blender's own icons, the app's shared haptics helper, the
 * number pad. Each call also watches fingers in `uiwindow` (a `UIWindow *`) for G2 (a resting
 * second finger gives fine adjustment). Main thread.
 */
void WM_sharit_kit_setup(void *uiwindow);
/**
 * The kit's icons (Blender's, by name) and the name as VoiceOver says it, without a window: for
 * native views shown before the kit's setup (the welcome sheet at the launch). Part of
 * #WM_sharit_kit_setup; once. Main thread.
 */
void WM_sharit_kit_icons(void);

}  // namespace blender

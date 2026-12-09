/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * SHARiT's own frame (iOS, plan step F2): what the rest of Blender tells it.
 */

#pragma once

#ifdef WITH_APPLE_CROSSPLATFORM

namespace blender {

/**
 * SHARiT's own frame may skip this region draw callback (the handle from
 * #ED_region_draw_cb_activate): for SHARiT's own callbacks that draw nothing in the sculpt view.
 * Any other callback (add-ons) hands the frame back to Blender's path.
 */
void WM_sharit_frame_safe_callback_add(void *handle);

}  // namespace blender

#endif

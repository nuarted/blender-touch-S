/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * The S on SHARiT's app menu (the top-left button of Classic's top bar), drawn from vectors so it
 * is sharp at the exact size it is shown. iOS only.
 */

#pragma once

#include <cstdint>

namespace blender::ed::sharit {

/**
 * Renders the S into `rgba`: `size` x `size` pixels, 8-bit RGBA with premultiplied alpha, bottom
 * row first (as `PixelBitmapDrawer` expects). Transparent around the S.
 */
void app_mark_render(int size, uint8_t *rgba);

}  // namespace blender::ed::sharit

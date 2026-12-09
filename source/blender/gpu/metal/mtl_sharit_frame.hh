/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT's own frame (F2): the Metal side's hook for the present (`mtl_context.mm`).
 */

#pragma once

#include <Metal/Metal.h>

namespace blender::gpu {

/** True (once) if SHARiT's frame was rendered straight into this drawable texture. */
bool mtl_sharit_frame_take_drawn(id<MTLTexture> drawable_texture);

}  // namespace blender::gpu

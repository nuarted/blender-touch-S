/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT: multisampled render targets resolved in tile memory (Metal only; used by the sculpt
 * renderer, `draw/engines/sharit_sculpt`). A multisampled texture is a render target only: it
 * can't be sampled, read back or given mipmaps. Its samples are resolved into a single-sampled
 * texture of the same format at the end of each render pass that draws into it.
 */

#pragma once

#include "GPU_texture.hh"

namespace blender {

namespace gpu {
class FrameBuffer;
}

/** The largest sample count up to \a wanted that the device renders to (1: none). */
int GPU_sharit_msaa_samples_supported(int wanted);

/**
 * A 2D render target with \a samples samples per pixel (1 gives an ordinary texture). With
 * #GPU_TEXTURE_USAGE_MEMORYLESS it lives in tile memory only (nothing is stored).
 */
gpu::Texture *GPU_sharit_texture_create_2d_msaa(const char *name,
                                                int width,
                                                int height,
                                                gpu::TextureFormat format,
                                                eGPUTextureUsage usage,
                                                int samples);

/**
 * Resolve the multisampled attachment \a slot of \a fb (a color slot, or -1 for depth) into
 * \a target at the end of every render pass on \a fb; nullptr stops it. The depth resolve keeps
 * sample 0. \a target needs the attachment's format and size.
 */
void GPU_sharit_framebuffer_msaa_resolve_set(gpu::FrameBuffer *fb,
                                             int slot,
                                             gpu::Texture *target);

}  // namespace blender

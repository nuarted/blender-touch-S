/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * -=S=- MSAA helpers for back-ends without the Metal implementation (Android/Vulkan): no
 * multisampling, so the sculpt engine draws single-sampled and needs no resolve.
 */

#include "GPU_sharit_msaa.hh"

namespace blender {

int GPU_sharit_msaa_samples_supported(const int /*wanted*/)
{
  return 1;
}

gpu::Texture *GPU_sharit_texture_create_2d_msaa(const char *name,
                                                const int width,
                                                const int height,
                                                const gpu::TextureFormat format,
                                                eGPUTextureUsage usage,
                                                const int /*samples*/)
{
  /* Memoryless is a Metal tile-memory hint; an ordinary attachment elsewhere. */
  usage = eGPUTextureUsage(usage & ~GPU_TEXTURE_USAGE_MEMORYLESS);
  return GPU_texture_create_2d(name, width, height, 1, format, usage, nullptr);
}

void GPU_sharit_framebuffer_msaa_resolve_set(gpu::FrameBuffer * /*fb*/,
                                             const int /*slot*/,
                                             gpu::Texture * /*target*/)
{
}

}  // namespace blender

/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT: multisampled render targets resolved in tile memory (see `GPU_sharit_msaa.hh`).
 */

#include "GPU_sharit_msaa.hh"

#include "mtl_context.hh"
#include "mtl_framebuffer.hh"
#include "mtl_sharit_msaa.hh"
#include "mtl_texture.hh"

namespace blender {

namespace gpu {

void mtl_sharit_msaa_descriptor(MTLTextureDescriptor *descriptor, const int samples)
{
  descriptor.textureType = MTLTextureType2DMultisample;
  descriptor.sampleCount = NSUInteger(samples);
  descriptor.mipmapLevelCount = 1;
  descriptor.arrayLength = 1;
}

void mtl_sharit_msaa_color_resolve(MTLRenderPassColorAttachmentDescriptor *attachment,
                                   MTLTexture *resolve,
                                   const GPUStoreOp store_action)
{
  if (resolve == nullptr) {
    attachment.resolveTexture = nil;
    return;
  }
  attachment.resolveTexture = resolve->get_metal_handle_base();
  attachment.storeAction = (store_action == GPU_STOREACTION_STORE) ?
                               MTLStoreActionStoreAndMultisampleResolve :
                               MTLStoreActionMultisampleResolve;
}

void mtl_sharit_msaa_depth_resolve(MTLRenderPassDepthAttachmentDescriptor *attachment,
                                   MTLTexture *resolve,
                                   const GPUStoreOp store_action)
{
  if (resolve == nullptr) {
    attachment.resolveTexture = nil;
    return;
  }
  attachment.resolveTexture = resolve->get_metal_handle_base();
  attachment.depthResolveFilter = MTLMultisampleDepthResolveFilterSample0;
  attachment.storeAction = (store_action == GPU_STOREACTION_STORE) ?
                               MTLStoreActionStoreAndMultisampleResolve :
                               MTLStoreActionMultisampleResolve;
}

int mtl_sharit_msaa_framebuffer_samples(MTLFrameBuffer *framebuffer)
{
  if (framebuffer == nullptr || !framebuffer->sharit_msaa_any) {
    return 1;
  }
  for (const int slot : IndexRange(GPU_FB_MAX_COLOR_ATTACHMENT)) {
    const MTLAttachment attachment = framebuffer->get_color_attachment(slot);
    if (attachment.used && attachment.texture) {
      return attachment.texture->sharit_msaa_samples;
    }
  }
  const MTLAttachment depth = framebuffer->get_depth_attachment();
  if (depth.used && depth.texture) {
    return depth.texture->sharit_msaa_samples;
  }
  return 1;
}

}  // namespace gpu

int GPU_sharit_msaa_samples_supported(const int wanted)
{
  gpu::MTLContext *ctx = gpu::MTLContext::get();
  if (ctx == nullptr || ctx->device == nil) {
    return 1;
  }
  for (int samples = wanted; samples > 1; samples /= 2) {
    if ([ctx->device supportsTextureSampleCount:NSUInteger(samples)]) {
      return samples;
    }
  }
  return 1;
}

gpu::Texture *GPU_sharit_texture_create_2d_msaa(const char *name,
                                                const int width,
                                                const int height,
                                                const gpu::TextureFormat format,
                                                const eGPUTextureUsage usage,
                                                const int samples)
{
  gpu::Texture *tex = GPU_texture_create_2d(name, width, height, 1, format, usage, nullptr);
  if (tex && samples > 1) {
    /* Metal textures are created when first used, so the descriptor takes the samples. */
    static_cast<gpu::MTLTexture *>(tex)->sharit_msaa_samples = samples;
  }
  return tex;
}

void GPU_sharit_framebuffer_msaa_resolve_set(gpu::FrameBuffer *fb,
                                             const int slot,
                                             gpu::Texture *target)
{
  gpu::MTLFrameBuffer *mtl_fb = static_cast<gpu::MTLFrameBuffer *>(fb);
  const int index = (slot < 0) ? GPU_FB_MAX_COLOR_ATTACHMENT : slot;
  BLI_assert(index >= 0 && index <= GPU_FB_MAX_COLOR_ATTACHMENT);
  gpu::MTLTexture *resolve = static_cast<gpu::MTLTexture *>(target);
  if (mtl_fb->sharit_msaa_resolve[index] == resolve) {
    return;
  }
  mtl_fb->sharit_msaa_resolve[index] = resolve;
  mtl_fb->sharit_msaa_any = true;
  mtl_fb->mark_dirty();
}

}  // namespace blender

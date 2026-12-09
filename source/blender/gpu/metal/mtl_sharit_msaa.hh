/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT: the Metal side of `GPU_sharit_msaa.hh`, called from small hooks in `mtl_texture.mm`,
 * `mtl_framebuffer.mm` and `mtl_shader.mm`. Nothing here runs for a frame-buffer that never had a
 * resolve target set, so the single-sampled path is unchanged.
 */

#pragma once

#include "GPU_framebuffer.hh"

#include <Metal/Metal.h>

namespace blender::gpu {

class MTLFrameBuffer;
class MTLTexture;

/** Turns a 2D texture descriptor into a multisampled one. */
void mtl_sharit_msaa_descriptor(MTLTextureDescriptor *descriptor, int samples);

/** Sets or clears the resolve of a color attachment (\a store_action as already resolved). */
void mtl_sharit_msaa_color_resolve(MTLRenderPassColorAttachmentDescriptor *attachment,
                                   MTLTexture *resolve,
                                   GPUStoreOp store_action);

/** Sets or clears the resolve of the depth attachment (sample 0 is kept). */
void mtl_sharit_msaa_depth_resolve(MTLRenderPassDepthAttachmentDescriptor *attachment,
                                   MTLTexture *resolve,
                                   GPUStoreOp store_action);

/** The sample count of the frame-buffer's attachments (1 unless a resolve was ever set). */
int mtl_sharit_msaa_framebuffer_samples(MTLFrameBuffer *framebuffer);

}  // namespace blender::gpu

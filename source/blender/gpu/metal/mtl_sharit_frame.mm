/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT's own frame (F2): the drawable as a render target, and its present without the copy
 * (see `GPU_sharit_frame.hh`).
 */

#import <QuartzCore/CAMetalLayer.h>

#include <atomic>

#include "BLI_map.hh"

#include "GPU_context.hh"
#include "GPU_sharit_frame.hh"

#include "mtl_context.hh"
#include "mtl_sharit_frame.hh"
#include "mtl_texture.hh"

namespace blender {

namespace gpu {

/** The drawable texture the frame was rendered into (main thread). */
static id<MTLTexture> g_drawn_texture = nil;

bool mtl_sharit_frame_take_drawn(id<MTLTexture> drawable_texture)
{
  if (g_drawn_texture == nil) {
    return false;
  }
  const bool drawn = (g_drawn_texture == drawable_texture);
  g_drawn_texture = nil;
  return drawn;
}

}  // namespace gpu

gpu::Texture *GPU_sharit_frame_wrap_drawable(void *mtl_texture)
{
  /* A handful of drawables cycle; a size change replaces them all. */
  static Map<void *, gpu::MTLTexture *> wrappers;
  id<MTLTexture> texture = (id<MTLTexture>)mtl_texture;
  if (texture == nil) {
    return nullptr;
  }
  if (gpu::MTLTexture *const *found = wrappers.lookup_ptr(mtl_texture)) {
    gpu::MTLTexture *wrapper = *found;
    if (int(texture.width) == wrapper->width_get() && int(texture.height) == wrapper->height_get())
    {
      return wrapper;
    }
  }
  if (wrappers.size() >= 8) {
    for (gpu::MTLTexture *wrapper : wrappers.values()) {
      delete wrapper;
    }
    wrappers.clear();
  }
  gpu::MTLTexture *wrapper = new gpu::MTLTexture("sharit_frame_drawable",
                                                 gpu::TextureFormat::SFLOAT_16_16_16_16,
                                                 gpu::GPU_TEXTURE_2D,
                                                 texture);
  wrappers.add_overwrite(mtl_texture, wrapper);
  return wrapper;
}

void GPU_sharit_frame_drawn(void *mtl_texture)
{
  gpu::g_drawn_texture = (id<MTLTexture>)mtl_texture;
}

/* Development (#GPU_sharit_canvas_wrap_info). */
static GPUSharitCanvasWrapInfo g_canvas_wrap_info;
static std::atomic<long> g_present_status = -1, g_present_error = 0, g_presents_completed = 0;

GPUSharitCanvasWrapInfo GPU_sharit_canvas_wrap_info()
{
  GPUSharitCanvasWrapInfo info = g_canvas_wrap_info;
  info.present_status = g_present_status.load();
  info.present_error = g_present_error.load();
  info.presents_completed = g_presents_completed.load();
  return info;
}

gpu::Texture *GPU_sharit_canvas_wrap_drawable(void *mtl_texture)
{
  /* Each canvas layer cycles a few drawables; a size change replaces them. Kept apart from the
   * frame's cache, so canvases and the frame don't evict each other's wrappers. */
  static Map<void *, gpu::MTLTexture *> wrappers;
  id<MTLTexture> texture = (id<MTLTexture>)mtl_texture;
  if (texture == nil) {
    return nullptr;
  }
  if (gpu::MTLTexture *const *found = wrappers.lookup_ptr(mtl_texture)) {
    gpu::MTLTexture *wrapper = *found;
    if (int(texture.width) == wrapper->width_get() && int(texture.height) == wrapper->height_get())
    {
      g_canvas_wrap_info.made = false;
      g_canvas_wrap_info.same_texture = wrapper->get_metal_handle_base() == texture;
      g_canvas_wrap_info.cache_size = int(wrappers.size());
      return wrapper;
    }
  }
  if (wrappers.size() >= 24) {
    for (gpu::MTLTexture *wrapper : wrappers.values()) {
      delete wrapper;
    }
    wrappers.clear();
  }
  gpu::MTLTexture *wrapper = new gpu::MTLTexture("sharit_canvas_drawable",
                                                 gpu::TextureFormat::SFLOAT_16_16_16_16,
                                                 gpu::GPU_TEXTURE_2D,
                                                 texture);
  wrappers.add_overwrite(mtl_texture, wrapper);
  g_canvas_wrap_info.made = true;
  g_canvas_wrap_info.same_texture = wrapper->get_metal_handle_base() == texture;
  g_canvas_wrap_info.cache_size = int(wrappers.size());
  return wrapper;
}

void GPU_sharit_canvas_present(void *mtl_drawable)
{
  id<CAMetalDrawable> drawable = (id<CAMetalDrawable>)mtl_drawable;
  gpu::MTLContext *ctx = gpu::MTLContext::get();
  if (drawable == nil || ctx == nullptr) {
    return;
  }
  /* Commit what was drawn into the drawable, then present it from a command buffer of its own on
   * the same queue (Metal runs a queue's command buffers in commit order). */
  GPU_flush();
  id<MTLCommandBuffer> cmdbuf = [ctx->queue commandBuffer];
  [cmdbuf presentDrawable:drawable];
  [cmdbuf addCompletedHandler:^(id<MTLCommandBuffer> done) {
    /* (Development: #GPU_sharit_canvas_wrap_info.) */
    g_present_status = long(done.status);
    g_present_error = done.error ? long(done.error.code) : 0;
    g_presents_completed++;
  }];
  [cmdbuf commit];
}

}  // namespace blender

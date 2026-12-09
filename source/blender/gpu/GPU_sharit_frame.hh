/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT's own frame (plan step F2, Metal only): the sculpt view drawn in one pass straight into
 * the screen's drawable. See `draw/engines/sharit_sculpt/sharit_frame.hh`.
 */

#pragma once

#include "GPU_texture.hh"

namespace blender {

/**
 * The drawable texture of the frame in progress (\a mtl_texture, an `id<MTLTexture>`) as a
 * texture to render into. Wrappers are kept per drawable texture (the layer cycles a few).
 */
gpu::Texture *GPU_sharit_frame_wrap_drawable(void *mtl_texture);

/**
 * The frame rendered straight into \a mtl_texture: its present then shows it as it is, without
 * the final copy of Blender's window image.
 */
void GPU_sharit_frame_drawn(void *mtl_texture);

/**
 * Touch (style 1) native editor canvases (`editors/sharit/sharit_editor_canvas`): the texture of
 * a canvas layer's drawable (\a mtl_texture, the layer's `nextDrawable.texture`) to render into
 * through the GPU module, with its own wrapper cache (canvas layers cycle their own drawables).
 */
gpu::Texture *GPU_sharit_canvas_wrap_drawable(void *mtl_texture);

/**
 * Presents a canvas layer's drawable (\a mtl_drawable, an `id<CAMetalDrawable>`) after everything
 * drawn into it so far: the GPU work is flushed, then a command buffer on the same queue presents
 * it (queue order puts it after the drawing), as the window's own present does.
 */
void GPU_sharit_canvas_present(void *mtl_drawable);

/**
 * Development (canvas checks, 2026-11-25: the black canvases): the canvas wrapper cache after the
 * last #GPU_sharit_canvas_wrap_drawable (whether that call made a wrapper or found one, whether
 * the wrapper's own texture is the drawable's texture, how many wrappers the cache holds) and the
 * last canvas present's command buffer as Metal completed it (its status, its error's code, how
 * many have completed; status -1 before the first).
 */
struct GPUSharitCanvasWrapInfo {
  bool made = false;
  bool same_texture = false;
  int cache_size = 0;
  long present_status = -1;
  long present_error = 0;
  long presents_completed = 0;
};
GPUSharitCanvasWrapInfo GPU_sharit_canvas_wrap_info();

}  // namespace blender

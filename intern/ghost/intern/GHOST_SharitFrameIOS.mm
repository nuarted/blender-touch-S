/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup GHOST
 *
 * SHARiT's own frame (plan step F2): the drawable of the frame in progress, for Blender to render
 * the sculpt view straight into (`draw/engines/sharit_sculpt/sharit_frame.hh`). It is the one
 * the present then shows (the display link's, or the view's current drawable).
 */

#import <MetalKit/MetalKit.h>

extern "C" void *GHOST_iosLinkDrawable();

/** The view whose frame is in progress (main thread; set by `drawInMTKView`). */
static MTKView *g_sharit_frame_view = nil;

extern "C" void GHOST_iosSharitFrameViewSet(void *view)
{
  g_sharit_frame_view = (MTKView *)view;
}

extern "C" void *GHOST_iosSharitFrameDrawableTexture()
{
  id<CAMetalDrawable> drawable = (id<CAMetalDrawable>)GHOST_iosLinkDrawable();
  if (drawable == nil && g_sharit_frame_view != nil) {
    drawable = g_sharit_frame_view.currentDrawable;
  }
  return drawable ? (void *)drawable.texture : nullptr;
}

/* Bench mode (`_sharit_frame.bench(True)`): SHARiT's frame renders into an offscreen texture, so
 * no drawable is taken for it and nothing is presented. Main thread. */
static bool g_sharit_frame_bench = false;
/** The view whose next present is skipped (the one SHARiT's frame drew for in bench mode). */
static MTKView *g_sharit_frame_skip_view = nil;

extern "C" void GHOST_iosSharitFrameBenchSet(bool on)
{
  g_sharit_frame_bench = on;
}

extern "C" bool GHOST_iosSharitFrameBench()
{
  return g_sharit_frame_bench;
}

extern "C" void GHOST_iosSharitFrameSkipPresent()
{
  g_sharit_frame_skip_view = g_sharit_frame_view;
}

/** Whether \a view's present is skipped (once); other views' swaps leave the request alone. */
extern "C" bool GHOST_iosSharitFrameTakeSkipPresent(void *view)
{
  if (view == nullptr || (MTKView *)view != g_sharit_frame_skip_view) {
    return false;
  }
  g_sharit_frame_skip_view = nil;
  return true;
}

/**
 * Input begins (a finger or the Pencil touches the glass, the Pencil starts to hover): the window
 * manager's function for it (`wm_sharit_frame.cc`, the wake frame), called on the main thread.
 */
static void (*g_sharit_frame_input_begin_fn)() = nullptr;

extern "C" void GHOST_iosSharitFrameInputBeginFnSet(void (*fn)())
{
  g_sharit_frame_input_begin_fn = fn;
}

extern "C" void GHOST_iosSharitFrameInputBegin()
{
  if (g_sharit_frame_input_begin_fn != nullptr && [NSThread isMainThread]) {
    g_sharit_frame_input_begin_fn();
  }
}

/**
 * A native editor canvas hands a gesture to Blender (`editors/sharit/sharit_editor_canvas.mm`):
 * GHOST's own touch-to-event path for it, registered by the window (`GHOST_WindowIOS.mm`). Its
 * phases, coordinates and rules are described there. False while none is registered.
 */
using GHOST_iosForwardPointerFn = bool (*)(
    int phase, double x_px, double y_px, bool pencil, float pressure, float tilt_x, float tilt_y);
static GHOST_iosForwardPointerFn g_forward_pointer_fn = nullptr;

extern "C" void GHOST_iosForwardPointerFnSet(GHOST_iosForwardPointerFn fn)
{
  g_forward_pointer_fn = fn;
}

extern "C" bool GHOST_iosForwardPointer(const int phase,
                                        const double x_px,
                                        const double y_px,
                                        const bool pencil,
                                        const float pressure,
                                        const float tilt_x,
                                        const float tilt_y)
{
  if (g_forward_pointer_fn == nullptr || ![NSThread isMainThread]) {
    return false;
  }
  return g_forward_pointer_fn(phase, x_px, y_px, pencil, pressure, tilt_x, tilt_y);
}

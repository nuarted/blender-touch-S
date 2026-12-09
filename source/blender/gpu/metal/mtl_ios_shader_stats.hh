/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * iOS: the time Metal spends compiling shaders (source to library, function specialization,
 * pipeline states), for the performance log (GHOST_SystemIOS.mm). The system's own shader cache
 * already keeps compiled code across launches and reinstalls (measured: 221 libraries in 19 ms
 * at launch), so these show where a real compile still happens (a new material, new code).
 */

#pragma once

#include <Metal/Metal.h>

namespace blender::gpu::ios_shader_stats {

enum class Step { Library = 0, Function, RenderPipeline, ComputePipeline, Count };

void record(Step step, double seconds);

/** A command buffer finished on the GPU (its GPU execution time). */
void record_gpu(id<MTLCommandBuffer> command_buffer);
/** The main command buffer was committed / completed (`_sharit_frame.finish()`). */
void record_main_commit();
void record_main_completed();
/** The CPU waited for the GPU (frame pacing, or a submit that waits). */
void record_wait(double seconds);

/**
 * Development: name the Metal encoders after Blender's framebuffers and debug groups (as with the
 * GPU debug flag) without the GPU debug flag's per-submit waits, for GPU traces. On while the newest
 * `Documents/gpu_labels_<n>` file says "on"; looked at every few seconds.
 */
bool labels_enabled();

/** A specialized function (timed). */
id<MTLFunction> new_function(id<MTLLibrary> library,
                             NSString *name,
                             MTLFunctionConstantValues *values,
                             NSError **r_error);

}  // namespace blender::gpu::ios_shader_stats

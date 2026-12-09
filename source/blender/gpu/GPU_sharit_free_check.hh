/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT crash hunt diagnostic: logs GPU objects freed while a draw still needs them. Off unless
 * the app is launched with the environment variable `SHARIT_FREE_CHECK=1`.
 *
 * During one draw-manager frame (#GPU_sharit_free_check_frame_begin to `_end`), every batch
 * recorded into a pass (with its vertex and index buffers) is remembered; a batch, vertex buffer,
 * index buffer, storage buffer or shader freed before the frame ends that was recorded is printed
 * with a backtrace ("[freecheck] ..."). Frees on any thread but the main one are printed too.
 */

#pragma once

namespace blender::gpu {
class Batch;
}

namespace blender {

/** True when `SHARIT_FREE_CHECK=1` was set at launch (read once). */
bool GPU_sharit_free_check_enabled();

void GPU_sharit_free_check_frame_begin();
void GPU_sharit_free_check_frame_end();

/** A batch was recorded into a draw pass. */
void GPU_sharit_free_check_record(const gpu::Batch *batch);
/** A storage buffer or shader was bound by a recorded command (optional extra coverage). */
void GPU_sharit_free_check_record_ptr(const void *ptr);

/** \a ptr (a \a what) is being freed. */
void GPU_sharit_free_check_freed(const void *ptr, const char *what);

/** Scope guard for one draw-manager frame. */
struct GPUSharitFreeCheckFrame {
  GPUSharitFreeCheckFrame()
  {
    GPU_sharit_free_check_frame_begin();
  }
  ~GPUSharitFreeCheckFrame()
  {
    GPU_sharit_free_check_frame_end();
  }
};

}  // namespace blender

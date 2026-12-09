/* SPDX-FileCopyrightText: 2023 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 */

#pragma once

#include "GPU_vertex_buffer.hh"
#include "MEM_guardedalloc.h"

#include "mtl_context.hh"

#include <Metal/Metal.h>

#include <atomic>

namespace blender::gpu {

MTLVertexFormat gpu_vertex_format_to_metal(VertAttrType vert_format);

/**
 * Waits until every command buffer committed so far has completed (callable from any thread).
 * Returns the milliseconds waited, or -1 if nothing was in flight.
 */
double mtl_wait_for_committed_work();
/**
 * -=S=-: the same, only while some buffer wraps host memory (#MTLVertBuf::wrap_host_memory): for
 * a caller about to write that memory in place, so no frame still being drawn reads a mix of the
 * old and the new (-1: nothing wrapped, or nothing in flight).
 */
double mtl_wait_for_work_reading_host_memory();
MTLVertexFormat gpu_type_to_metal_vertex_format(shader::Type type);

class MTLVertBuf : public VertBuf {
  friend class gpu::MTLTexture; /* For buffer texture. */
  friend class MTLBatch;
  friend class MTLStorageBuf;    /* For bind as SSBO resource access and copy sub. */
  friend class MTLBottomLevelAS; /* For acceleration structure geometry. */

 private:
  /** Metal buffer allocation. */
  gpu::MTLBuffer *vbo_ = nullptr;
  /** Texture used if the buffer is bound as buffer texture. Init on first use. */
  gpu::Texture *buffer_texture_ = nullptr;
  /**
   * Defines whether the buffer handle is wrapped by this MTLVertBuf, i.e. we do not own it and
   * should not free it.
   */
  bool is_wrapper_ = false;
  /**
   * Requested allocation size for Metal buffer.
   * Differs from raw buffer size as alignment is not included.
   */
  uint64_t alloc_size_ = 0;
  /** Whether existing allocation has been submitted for use by the GPU. */
  bool contents_in_flight_ = false;
  /* SSBO wrapper for bind_as_ssbo support. */
  MTLStorageBuf *ssbo_wrapper_ = nullptr;
  /**
   * #wrap_host_memory: `vbo_` is a no-copy buffer around the pages holding host memory owned
   * elsewhere, and the data starts `vbo_offset_` bytes into it. Bound as vertex buffer of a batch
   * or as SSBO (#MTLStorageBuf::get_metal_buffer_offset); not as texture or copy source.
   */
  bool is_host_wrapper_ = false;
  uint64_t vbo_offset_ = 0;
  /** The wrapped host memory was freed (the GPU was waited for first): wrap again before use. */
  std::atomic<bool> host_freed_ = false;

  /* Fetch Metal buffer and offset into allocation if necessary.
   * Access limited to friend classes. */
  id<MTLBuffer> get_metal_buffer()
  {
    BLI_assert(vbo_ != nullptr);
    vbo_->debug_ensure_used();
    return vbo_->get_metal_buffer();
  }

 public:
  MTLVertBuf();
  ~MTLVertBuf() override;

  void bind();
  void flag_used();

  void update_sub(uint start, uint len, const void *data) override;
  void copy_sub(VertBuf &source_buf,
                uint source_first_vertex,
                uint dest_first_vertex,
                uint vertex_len) override;

  void read(void *data) const override;

  void wrap_handle(uint64_t handle) override;
  bool wrap_host_memory(const void *data, size_t size) override;
  bool host_memory_freed() const override
  {
    return host_freed_.load(std::memory_order_relaxed);
  }
  /** Called (any thread) when the wrapped memory is about to be freed. */
  void flag_host_memory_freed()
  {
    host_freed_.store(true, std::memory_order_relaxed);
  }

 protected:
  void acquire_data() override;
  void resize_data() override;
  void release_data() override;
  void upload_data() override;
  void bind_as_ssbo(uint binding) override;
  void bind_as_texture(uint binding) override;

  MEM_CXX_CLASS_ALLOC_FUNCS("MTLVertBuf");
};

}  // namespace blender::gpu

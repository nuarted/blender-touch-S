/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * Limit surface evaluation of large batches on the GPU with OpenSubdiv's Metal compute evaluator
 * (#EvalOutputAPI::evaluatePatchesLimitMetal). Multires evaluates millions of points when
 * subdividing or rebuilding its grids; the CPU evaluator does them one at a time.
 *
 * The evaluator keeps its control points in CPU memory (#CpuEvalOutput): they are copied to a
 * Metal buffer when they change (#EvalOutputAPI::data_generation_). One device, queue and
 * compiled kernel serve the whole process, and GPU work is serialized by a mutex, so this can be
 * called from any thread. Compiled with ARC.
 */

#import <Metal/Metal.h>

#include <dispatch/dispatch.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <memory>
#include <mutex>

#include <opensubdiv/osd/mtlCommon.h>
#include <opensubdiv/osd/mtlComputeEvaluator.h>
#include <opensubdiv/osd/mtlPatchTable.h>
#include <opensubdiv/osd/types.h>

#include "internal/evaluator/eval_output.h"
#include "internal/evaluator/patch_map.h"
#include "opensubdiv_capi_type.hh"
#include "opensubdiv_evaluator.hh"

using OpenSubdiv::Osd::BufferDescriptor;
using OpenSubdiv::Osd::MTLComputeEvaluator;
using OpenSubdiv::Osd::MTLContext;
using OpenSubdiv::Osd::MTLPatchTable;
using OpenSubdiv::Osd::PatchCoord;

namespace blender::opensubdiv {

namespace {

/** The process' Metal device, queue, compiled patch kernel and scratch buffers. */
struct MetalShared {
  std::mutex mutex;
  bool tried = false;
  id<MTLDevice> device = nil;
  id<MTLCommandQueue> queue = nil;
  MTLContext context;
  MTLComputeEvaluator *evaluator = nullptr;
  id<MTLBuffer> coords = nil;
  id<MTLBuffer> P = nil;
  id<MTLBuffer> dPdu = nil;
  id<MTLBuffer> dPdv = nil;
};

MetalShared &metal_shared()
{
  static MetalShared shared;
  return shared;
}

/** Called with the mutex held. */
bool metal_shared_ensure(MetalShared &shared)
{
  if (shared.tried) {
    return shared.evaluator != nullptr;
  }
  shared.tried = true;
  shared.device = MTLCreateSystemDefaultDevice();
  if (shared.device == nil) {
    return false;
  }
  shared.queue = [shared.device newCommandQueue];
  if (shared.queue == nil) {
    return false;
  }
  shared.context.device = shared.device;
  shared.context.commandQueue = shared.queue;
  /* Positions and both derivatives, 3 floats each, tightly packed. */
  const BufferDescriptor desc(0, 3, 3);
  shared.evaluator = MTLComputeEvaluator::Create(desc, desc, desc, desc, &shared.context);
  return shared.evaluator != nullptr;
}

id<MTLBuffer> buffer_ensure(id<MTLDevice> device, id<MTLBuffer> buffer, const size_t size)
{
  if (buffer != nil && buffer.length >= size) {
    return buffer;
  }
  /* Some room to grow, so a run of slightly larger batches doesn't reallocate each time. */
  return [device newBufferWithLength:std::max<size_t>(size + size / 8, 256)
                             options:MTLResourceStorageModeShared];
}

}  // namespace

struct EvalOutputAPI::MetalData {
  MTLPatchTable *patch_table = nullptr;
  id<MTLBuffer> source = nil;
  uint64_t source_generation = 0;
};

void metal_data_free(EvalOutputAPI::MetalData *metal)
{
  if (metal == nullptr) {
    return;
  }
  std::lock_guard lock(metal_shared().mutex);
  delete metal->patch_table;
  delete metal;
}

bool EvalOutputAPI::evaluatePatchesLimitMetal(const OpenSubdiv_PatchCoord *patch_coords,
                                              const int num_patch_coords,
                                              float *P,
                                              float *dPdu,
                                              float *dPdv)
{
  if (num_patch_coords <= 0) {
    return true;
  }
  if (far_patch_table_ == nullptr || P == nullptr || dPdu == nullptr || dPdv == nullptr) {
    return false;
  }
  int num_source = 0;
  const float *source = implementation_->cpuSourceData(&num_source);
  if (source == nullptr || num_source <= 0) {
    return false;
  }

  /* Patch lookups on the CPU, in parallel, before taking the GPU lock. */
  std::unique_ptr<PatchCoord[]> coords(new PatchCoord[num_patch_coords]);
  {
    const PatchMap *patch_map = patch_map_;
    PatchCoord *coords_data = coords.get();
    constexpr int chunk = 16384;
    const size_t chunks = size_t(num_patch_coords + chunk - 1) / chunk;
    dispatch_apply(
        chunks, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(const size_t c) {
          const int begin = int(c) * chunk;
          const int end = std::min(begin + chunk, num_patch_coords);
          for (int i = begin; i < end; i++) {
            const OpenSubdiv_PatchCoord &coord = patch_coords[i];
            const OpenSubdiv::Far::PatchTable::PatchHandle *handle = patch_map->FindPatch(
                coord.ptex_face, coord.u, coord.v);
            coords_data[i] = PatchCoord(*handle, coord.u, coord.v);
          }
        });
  }

  MetalShared &shared = metal_shared();
  std::lock_guard lock(shared.mutex);
  @autoreleasepool {
    if (!metal_shared_ensure(shared)) {
      return false;
    }
    if (metal_ == nullptr) {
      metal_ = new MetalData();
    }
    if (metal_->patch_table == nullptr) {
      metal_->patch_table = MTLPatchTable::Create(far_patch_table_, &shared.context);
      if (metal_->patch_table == nullptr) {
        return false;
      }
    }
    const size_t source_size = size_t(num_source) * 3 * sizeof(float);
    if (metal_->source == nil || metal_->source.length != source_size ||
        metal_->source_generation != data_generation_)
    {
      metal_->source = [shared.device newBufferWithBytes:source
                                                  length:source_size
                                                 options:MTLResourceStorageModeShared];
      if (metal_->source == nil) {
        return false;
      }
      metal_->source_generation = data_generation_;
    }

    const size_t coords_size = size_t(num_patch_coords) * sizeof(PatchCoord);
    const size_t out_size = size_t(num_patch_coords) * 3 * sizeof(float);
    shared.coords = buffer_ensure(shared.device, shared.coords, coords_size);
    shared.P = buffer_ensure(shared.device, shared.P, out_size);
    shared.dPdu = buffer_ensure(shared.device, shared.dPdu, out_size);
    shared.dPdv = buffer_ensure(shared.device, shared.dPdv, out_size);
    if (shared.coords == nil || shared.P == nil || shared.dPdu == nil || shared.dPdv == nil) {
      return false;
    }
    memcpy(shared.coords.contents, coords.get(), coords_size);

    const BufferDescriptor desc(0, 3, 3);
    const bool ok = shared.evaluator->EvalPatches(metal_->source,
                                                  desc,
                                                  shared.P,
                                                  desc,
                                                  shared.dPdu,
                                                  desc,
                                                  shared.dPdv,
                                                  desc,
                                                  num_patch_coords,
                                                  shared.coords,
                                                  metal_->patch_table->GetPatchArrays(),
                                                  metal_->patch_table->GetPatchIndexBuffer(),
                                                  metal_->patch_table->GetPatchParamBuffer(),
                                                  &shared.context);
    if (!ok) {
      return false;
    }
    /* Waits for the queue (the evaluation is on it already). */
    MTLComputeEvaluator::Synchronize(&shared.context);
    memcpy(P, shared.P.contents, out_size);
    memcpy(dPdu, shared.dPdu.contents, out_size);
    memcpy(dPdv, shared.dPdv.contents, out_size);
  }

  /* A point the GPU couldn't evaluate (not finite) is evaluated again on the CPU. */
  int64_t redone = 0;
  for (int i = 0; i < num_patch_coords; i++) {
    const float *p = P + i * 3, *du = dPdu + i * 3, *dv = dPdv + i * 3;
    bool finite = true;
    for (int c = 0; c < 3; c++) {
      finite &= std::isfinite(p[c]) && std::isfinite(du[c]) && std::isfinite(dv[c]);
    }
    if (!finite) {
      evaluatePatchesLimit(patch_coords + i, 1, P + i * 3, dPdu + i * 3, dPdv + i * 3);
      redone++;
    }
  }
  if (redone > 0) {
    fprintf(stderr,
            "SHARiT subdiv Metal: %lld of %d points not finite on the GPU, redone on the CPU\n",
            (long long)redone,
            num_patch_coords);
  }
  return true;
}

}  // namespace blender::opensubdiv

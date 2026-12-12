/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * -=S=-: the GPU sculpting kernels compiled ahead, off the main thread (Objective-C++, for
 * `sculpt_gpu.mm` and `sculpt_gpu_mesh.mm`).
 *
 * (12-09, the user, on the iPad: "very first press when I hit symmetry, toggle it on, and hit X to
 * make it X symmetry, it freezes for a little while, a couple of seconds ... I kind of kept
 * tapping it because I thought the whole program froze"; and "the very first time I ever touch
 * the pencil to the geometry, there's always a long pause".)
 *
 * Metal compiles a module's kernels from their source the first time after an install or an
 * update: thousands of lines and dozens of pipelines, seconds of work (afterwards its cache on
 * disk answers in milliseconds). That was done on the main thread by whatever first needed the
 * kernels: the mesh's normals after its mirror was switched (the mesh is evaluated again), the
 * first hover over the mesh, the first dab.
 *
 * Now each module's kernels are compiled once on a utility thread, a second after the app's first
 * frame is on the screen (#kernels_compile_when_app_draws), with Metal alone (its own device;
 * nothing of Blender's GPU context). The module takes the finished pipelines from here
 * (#KernelWarmUp::pipeline): its setup on the main thread compiles nothing.
 *
 * Nothing waits for the compile. Until a module has taken the kernels up, every call of it
 * declines and Blender's own code on the CPU does the work, as for a mesh too small for the GPU.
 * A module takes them up only between strokes: when a stroke or a filter begins, or, if none has
 * begun yet, on the main thread when the compile ends. Never inside a stroke.
 */

#pragma once

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

#include <mach/mach.h>

#include <atomic>
#include <cstdlib>
#include <mutex>

namespace blender::ed::sculpt_paint::gpu_sculpt {

/** The kernels' compile options: IEEE math, as on the CPU (the results are checked against the
 * CPU path). */
inline MTLCompileOptions *kernel_compile_options()
{
  MTLCompileOptions *options = [[MTLCompileOptions alloc] init];
  if (@available(iOS 18.0, macOS 15.0, *)) {
    options.mathMode = MTLMathModeSafe;
  }
  else {
    options.fastMathEnabled = NO;
  }
  return options;
}

/**
 * Bench builds, for the tests of the first compile (`SHARIT_GPU_KERNELS_COLD=<seconds>` in the
 * app's environment): the seconds, or a negative number without it. With it the kernels' source
 * ends in a line that is new at every launch, so Metal's cache does not know the source and
 * compiles it again (the pipelines may still come from the cache: a truly first compile needs
 * the cache folder moved aside); and the kernels are held "not ready" that many seconds longer,
 * so a test can act while they are. Not in the iPad app (`WITH_SHARIT_IPAD`): the variable is
 * not read there.
 */
inline double kernel_cold_seconds()
{
#ifdef WITH_SHARIT_IPAD
  return -1.0;
#else
  static const double seconds = []() {
    const char *value = getenv("SHARIT_GPU_KERNELS_COLD");
    return (value && value[0]) ? atof(value) : -1.0;
  }();
  return seconds;
#endif
}

/** The queue the modules' kernels are compiled on, one module after the other: utility (the
 * first seconds of drawing come first, but it is to finish soon). */
inline dispatch_queue_t kernel_compile_queue()
{
  static dispatch_queue_t queue = dispatch_queue_create(
      "sharit.sculpt.kernels",
      dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
  return queue;
}

/** The app's memory in use, megabytes (what iPadOS counts against it). */
inline double kernel_footprint_mb()
{
  task_vm_info_data_t info;
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, task_info_t(&info), &count) != KERN_SUCCESS) {
    return 0.0;
  }
  return double(info.phys_footprint) / (1024.0 * 1024.0);
}

/** One module's kernels, compiled ahead of their first use. */
class KernelWarmUp {
  std::mutex mutex_;
  bool started_ = false;
  /** Set last by the compile; what is below it is written before and only read after. */
  std::atomic<bool> ready_ = false;
  id<MTLDevice> device_ = nil;
  NSDictionary<NSString *, id<MTLComputePipelineState>> *pipelines_ = nil;

 public:
  /**
   * Begins the compile on #kernel_compile_queue; once, later calls do nothing. `source`: the
   * module's whole source. `ready_on_main`: called on the main thread when the compile is over
   * (the module takes the kernels up there if no stroke has begun, see the file's comment).
   */
  void start(NSString *(*source)(), const char *name, void (*ready_on_main)())
  {
    {
      std::lock_guard lock(mutex_);
      if (started_) {
        return;
      }
      started_ = true;
    }
    dispatch_async(kernel_compile_queue(), ^{
      this->compile(source, name);
      dispatch_async(dispatch_get_main_queue(), ^{
        ready_on_main();
      });
    });
  }

  /** The compile is over (its pipelines may be asked for; none if it failed). */
  bool ready() const
  {
    return ready_.load(std::memory_order_acquire);
  }

  /** The device the kernels were compiled for; nil without Metal. After #ready. */
  id<MTLDevice> device() const
  {
    return device_;
  }

  /** The kernel `name` as a pipeline; nil if it is not in the source or did not compile. After
   * #ready. */
  id<MTLComputePipelineState> pipeline(NSString *name) const
  {
    return pipelines_[name];
  }

 private:
  void compile(NSString *(*source)(), const char *name)
  {
    const CFTimeInterval begin = CACurrentMediaTime();
    const double memory_before = kernel_footprint_mb();
    const double hold = kernel_cold_seconds();
    NSMutableDictionary<NSString *, id<MTLComputePipelineState>> *pipelines =
        [NSMutableDictionary dictionary];
    @autoreleasepool {
      id<MTLDevice> device = MTLCreateSystemDefaultDevice();
      NSString *text = source();
      if (hold >= 0.0) {
        text = [text stringByAppendingFormat:@"\n// cold %@\n", [[NSUUID UUID] UUIDString]];
      }
      NSError *error = nil;
      id<MTLLibrary> library = device ? [device newLibraryWithSource:text
                                                             options:kernel_compile_options()
                                                               error:&error] :
                                        nil;
      if (library == nil) {
        /* (Once: the module then stays on the CPU, as before when its compile failed.) */
        NSLog(@"-=S=- GPU sculpting (%s): kernels failed to compile: %@", name, error);
      }
      for (NSString *function_name in library.functionNames) {
        id<MTLFunction> function = [library newFunctionWithName:function_name];
        if (function.functionType != MTLFunctionTypeKernel) {
          continue;
        }
        NSError *pipeline_error = nil;
        id<MTLComputePipelineState> state = [device
            newComputePipelineStateWithFunction:function
                                          error:&pipeline_error];
        if (state == nil) {
          NSLog(@"-=S=- GPU sculpting (%s): no pipeline %@: %@", name, function_name,
                pipeline_error);
          continue;
        }
        pipelines[function_name] = state;
      }
      device_ = device;
    }
    pipelines_ = pipelines;
    const double took = CACurrentMediaTime() - begin;
    const double memory = kernel_footprint_mb() - memory_before;
    if (hold > 0.0) {
      [NSThread sleepForTimeInterval:hold];
    }
    /* (The tests read this line as "ready".) */
    NSLog(@"-=S=- GPU sculpting (%s): %d kernels compiled ahead in %.0f ms, %+.1f MB", name,
          int(pipelines.count), took * 1000.0, memory);
    ready_.store(true, std::memory_order_release);
  }
};

/**
 * Runs `begin` (a module's #KernelWarmUp::start) `after` seconds after the app's first frame is
 * on the screen: GHOST says so once ("SharitFirstFrameDrawn", `GHOST_SystemIOS.mm`). Without that
 * word (a build whose loop does not say it), 20 s after the app's run loop first turns. Called
 * when the app starts (the modules' registrars); #KernelWarmUp::start also runs at a stroke's
 * begin, so whichever comes first begins the compile. The modules' compiles run one after the
 * other in the order they begin: plain meshes first (`after` 1 s), multires second (1.5 s).
 */
inline void kernels_compile_when_app_draws(void (*begin)(), const double after)
{
  [[NSNotificationCenter defaultCenter]
      addObserverForName:@"SharitFirstFrameDrawn"
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(after * NSEC_PER_SEC)),
                               dispatch_get_main_queue(),
                               ^{
                                 begin();
                               });
              }];
  dispatch_async(dispatch_get_main_queue(), ^{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t((20.0 + after) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(),
                   ^{
                     begin();
                   });
  });
}

/** The multires module (`sculpt_gpu.mm`): a stroke or a filter begins (#mesh_stroke_begin is the
 * one place both modules hear of it). */
void grids_kernels_stroke_begin();

}  // namespace blender::ed::sculpt_paint::gpu_sculpt

/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Development benchmark: what Liquid Glass and the native editors cost on the iPad.
 *
 * Asked for with `Documents/sharit_glass_bench_request`, it runs three 4 s phases while the test
 * script keeps the 3D view moving: no glass, the touch layout's glass (decision 13: top-row
 * groups, the tool column, the dock, the asset shelf and the puck, as regular glass over the
 * moving picture), and no glass again. For each phase it records frame intervals, Blender's own
 * GPU time per frame (`GPU_ios_bench_take`, which nothing else resets) and the process memory
 * footprint. It also builds one native Object tab off screen and reports what that adds to the
 * footprint. The report goes to `Documents/run/sharit_glass_bench.txt`.
 *
 * System glass is composited by iOS's render server, not in SHARiT's own Metal work; its share
 * of the GPU shows in Blender's GPU time only as contention. The test script on the Mac records
 * an Instruments Metal System Trace alongside for the compositor's own share.
 */

#import <UIKit/UIKit.h>

#include <mach/mach.h>
#include <sys/stat.h>

#include <algorithm>
#include <string>
#include <vector>

#include "BKE_context.hh"
#include "BLI_listbase_iterator.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_windowmanager_types.h"

#include "WM_api.hh"

#include "sharit_internal.hh"

#import "SKGlass.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "This file must be compiled with ARC."
#endif

extern "C" void GPU_ios_bench_take(double *r_gpu_ms, int *r_buffers);

using namespace blender;
using namespace blender::ed::sharit;

static double footprint_mb()
{
  task_vm_info_data_t info;
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) {
    return -1.0;
  }
  return double(info.phys_footprint) / (1024.0 * 1024.0);
}

/** The touch layout's glass (decision 13), sized as the prototype: 44 pt groups, 15 pt radius. */
static UIView *make_touch_layout_glass(CGRect bounds)
{
  UIView *root = [[UIView alloc] initWithFrame:bounds];
  root.userInteractionEnabled = NO;
  root.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  const CGFloat w = bounds.size.width, h = bounds.size.height;
  auto glass = [&](CGRect frame, SKGlassShape shape) {
    SKGlassView *g = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:shape];
    g.frame = frame;
    g.minimumCornerRadius = 15.0;
    [root addSubview:g];
    return g;
  };
  /* Top row: mode and menu (left), transform group (centre), shading and overlays (right). */
  glass(CGRectMake(16, 56, 132, 44), SKGlassShapeCapsule);
  glass(CGRectMake(w * 0.5 - 150, 56, 300, 44), SKGlassShapeCapsule);
  glass(CGRectMake(w - 16 - 360, 56, 360, 44), SKGlassShapeCapsule);
  /* Tool column (left) with undo and redo at its foot. */
  glass(CGRectMake(16, 116, 52, 440), SKGlassShapeConcentric);
  glass(CGRectMake(16, 566, 52, 96), SKGlassShapeConcentric);
  /* The dock (right): one floating panel, Outliner above Properties. */
  SKGlassView *dock = glass(CGRectMake(w - 16 - 340, 116, 340, h - 116 - 200),
                            SKGlassShapeConcentric);
  UIView *content = [[UIView alloc] initWithFrame:CGRectInset(dock.bounds, 8, 8)];
  content.backgroundColor = SKTheme.contentCard; /* Dock content is solid (design §0). */
  content.layer.cornerRadius = 10.0;
  content.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [dock.contentView addSubview:content];
  /* Asset shelf (bottom) and the puck (bottom left). */
  glass(CGRectMake(w * 0.5 - 450, h - 16 - 120, 900, 120), SKGlassShapeConcentric);
  glass(CGRectMake(24, h - 24 - 120, 120, 120), SKGlassShapeCircle);
  return root;
}

struct BenchPhase {
  const char *name;
  bool glass;
  std::vector<double> intervals;
  double gpu_ms = 0.0;
  int buffers = 0;
  double footprint = 0.0;
};

@class SHGlassBench;
static SHGlassBench *g_bench = nil;

@interface SHGlassBench : NSObject
@property(nonatomic, strong) CADisplayLink *link;
@property(nonatomic, strong) UIView *glass;
@end

@implementation SHGlassBench {
  std::vector<BenchPhase> _phases;
  size_t _phase;
  CFTimeInterval _phase_start;
  CFTimeInterval _last;
  double _panels_mb;
  FILE *_out;
}

- (void)startWithPanelsFootprint:(double)panels_mb
{
  _panels_mb = panels_mb;
  _phases = {{"no glass", false}, {"glass (touch layout)", true}, {"no glass again", false}};
  _phase = 0;
  UIView *container = native_container();
  if (container) {
    _glass = make_touch_layout_glass(container.bounds);
    _glass.hidden = YES;
    [container addSubview:_glass];
  }
  [self sk_beginPhase];
  _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(step:)];
  _link.preferredFrameRateRange = CAFrameRateRangeMake(120, 120, 120);
  [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)sk_beginPhase
{
  _glass.hidden = !_phases[_phase].glass;
  double gpu = 0.0;
  int buffers = 0;
  GPU_ios_bench_take(&gpu, &buffers); /* Start this phase's count from zero. */
  _phase_start = CACurrentMediaTime();
  _last = _phase_start;
  trace("glass bench: phase %s", _phases[_phase].name);
}

- (void)step:(CADisplayLink *)link
{
  const CFTimeInterval now = CACurrentMediaTime();
  BenchPhase &phase = _phases[_phase];
  phase.intervals.push_back((now - _last) * 1000.0);
  _last = now;
  if (now - _phase_start < 4.0) {
    return;
  }
  GPU_ios_bench_take(&phase.gpu_ms, &phase.buffers);
  phase.footprint = footprint_mb();
  _phase++;
  if (_phase < _phases.size()) {
    [self sk_beginPhase];
    return;
  }
  [_link invalidate];
  _link = nil;
  [_glass removeFromSuperview];
  _glass = nil;
  native_container_tidy();
  [self sk_report];
}

- (void)sk_report
{
  const std::string path = documents_dir() + "/run/sharit_glass_bench.txt";
  FILE *f = fopen(path.c_str(), "w");
  if (f == nullptr) {
    return;
  }
  fprintf(f, "[bench] SHARiT glass and memory (L3 proof 5)\n");
  double base_gpu = 0.0, glass_gpu = 0.0, base_avg = 0.0, glass_avg = 0.0;
  for (const BenchPhase &p : _phases) {
    std::vector<double> v = p.intervals;
    if (!v.empty()) {
      v.erase(v.begin()); /* The first interval spans the phase switch. */
    }
    std::vector<double> sorted = v;
    std::sort(sorted.begin(), sorted.end());
    double sum = 0.0;
    int missed = 0;
    for (double ms : v) {
      sum += ms;
      missed += ms > 12.5 ? 1 : 0;
    }
    const double avg = v.empty() ? 0.0 : sum / v.size();
    const double p95 = sorted.empty() ? 0.0 : sorted[size_t(sorted.size() * 0.95)];
    const double p99 = sorted.empty() ? 0.0 : sorted[size_t(sorted.size() * 0.99)];
    const double worst = sorted.empty() ? 0.0 : sorted.back();
    const double gpu_per = p.buffers ? p.gpu_ms / p.buffers : 0.0;
    fprintf(f,
            "[bench] %-22s %4zu frames, %.2f ms average, p95 %.2f, p99 %.2f, worst %.1f, "
            "missed at 120 Hz %d; Blender GPU %.2f ms per command buffer (%d buffers, %.0f "
            "ms/s); footprint %.0f MB\n",
            p.name,
            v.size(),
            avg,
            p95,
            p99,
            worst,
            missed,
            gpu_per,
            p.buffers,
            p.gpu_ms / 4.0,
            p.footprint);
    if (p.glass) {
      glass_gpu = gpu_per;
      glass_avg = avg;
    }
    else if (base_gpu == 0.0) {
      base_gpu = gpu_per;
      base_avg = avg;
    }
  }
  fprintf(f,
          "[measure] glass: frame interval %+.2f ms, Blender's GPU time per buffer %+.2f ms "
          "(contention only; the compositor's own share is in the Metal System Trace)\n",
          glass_avg - base_avg,
          glass_gpu - base_gpu);
  fprintf(f, "[measure] memory: one native Object tab adds %.1f MB to the footprint\n",
          _panels_mb);
  fprintf(f, "[bench] done\n");
  fclose(f);
  trace("glass bench: report written");
  g_bench = nil;
}

@end

namespace blender::ed::sharit {

/** The footprint one native Object tab adds: built off screen in the Properties region. */
static double panels_footprint_cost(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr) {
    return -1.0;
  }
  for (ScrArea &area : screen->areabase) {
    if (area.spacetype != SPACE_PROPERTIES) {
      continue;
    }
    for (ARegion &region : area.regionbase) {
      if (region.regiontype != RGN_TYPE_WINDOW) {
        continue;
      }
      const double before = footprint_mb();
      native_panel_build_offscreen(C, win, &area, &region);
      return footprint_mb() - before;
    }
  }
  return -1.0;
}

void bench_tick(bContext *C)
{
  static double last_check = 0.0;
  const double now = CACurrentMediaTime();
  if (g_bench != nil || now - last_check < 1.0) {
    return;
  }
  last_check = now;
  const std::string request = documents_dir() + "/sharit_glass_bench_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  unlink(request.c_str());
  /* Outside Blender's draw, with the context of the window the request came in. */
  dispatch_async(dispatch_get_main_queue(), ^{
    const double panels_mb = panels_footprint_cost(C);
    g_bench = [[SHGlassBench alloc] init];
    [g_bench startWithPanelsFootprint:panels_mb];
  });
}

}  // namespace blender::ed::sharit

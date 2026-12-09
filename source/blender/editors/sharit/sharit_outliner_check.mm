/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Self-test of the native Outliner (development only, bench-only: not part of the product's
 * code). Serves `Documents/sharit_outliner_selftest_request`, report
 * `Documents/run/sharit_outliner_selftest.txt`, ending in "[selftest] done". The Outliner's tick
 * (`sharit_outliner.mm`, #outliner_tick) sees the request and calls #ol_selftest here; what the
 * two files share is in `sharit_outliner_private.hh`.
 *
 * Compiled with ARC.
 */

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <chrono>
#include <functional>
#include <cmath>
#include <map>
#include <string>
#include <sys/stat.h>
#include <vector>

#include "MEM_guardedalloc.h"

#include "BLI_rect.hh"
#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_utildefines.hh"

#include "DNA_collection_types.h"
#include "DNA_layer_types.h"
#include "DNA_object_types.h"
#include "DNA_outliner_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_windowmanager_types.h"

#include "BKE_collection.hh"
#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_layer.hh"
#include "BKE_lib_id.hh"
#include "BKE_main.hh"
#include "BKE_report.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "DEG_depsgraph.hh"
#include "DEG_depsgraph_build.hh"

#include "ED_object.hh"
#include "ED_outliner.hh"
#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_panels.hh"
#include "ED_undo.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "UI_view2d.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "../space_outliner/outliner_intern.hh"
#include "../space_outliner/tree/tree_element.hh"
#include "../interface/interface_intern.hh" /* (Development: the labels of Blender's popup.) */

#import "SKButton.h"
#import "SKHaptics.h"
#import "SKItems.h"
#import "SKMisc.h"
#import "SKModifiers.h"
#import "SKTheme.h"

#include "sharit_internal.hh"
#include "sharit_door.hh"
#include "sharit_keys.hh"
#include "sharit_panel_bind.hh"
#include "sharit_outliner_private.hh"

#if !__has_feature(objc_arc)
#  error "sharit_outliner_check.mm must be compiled with -fobjc-arc"
#endif

using namespace blender;
using namespace blender::ed::outliner;
using namespace blender::ed::sharit;
using namespace blender::ed::sharit::outliner_private;

/* -------------------------------------------------------------------- */
/** \name Self-test (development: `Documents/sharit_outliner_selftest_request`)
 *
 * Opens every tree item, then scrolls the native list from top to bottom and back with a display
 * link while Blender's main loop keeps running, and records frame intervals (stalls of the main
 * thread, which Blender and UIKit share, show as long ones). Then checks selection, the eye,
 * drag and drop and pinch through the same code paths as touches.
 * \{ */

@interface SHOutlinerScrollTest : NSObject
@property(nonatomic, weak) SHOutlinerHost *host;
@property(nonatomic, strong) CADisplayLink *link;
@property(nonatomic) CFTimeInterval start;
@property(nonatomic) CFTimeInterval last;
@property(nonatomic) double duration;
@property(nonatomic) std::vector<double> *intervals;
@property(nonatomic, copy) void (^completion)(void);
@end

@implementation SHOutlinerScrollTest

- (void)begin
{
  self.intervals = new std::vector<double>();
  self.duration = 6.0;
  self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(step:)];
  self.link.preferredFrameRateRange = CAFrameRateRangeMake(120, 120, 120);
  [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  self.start = CACurrentMediaTime();
  self.last = self.start;
  self.host.worstLayoutMs = 0.0;
}

- (void)step:(CADisplayLink *)link
{
  const CFTimeInterval now = CACurrentMediaTime();
  self.intervals->push_back((now - self.last) * 1000.0);
  self.last = now;
  SHOutlinerHost *host = self.host;
  const double t = (now - self.start) / self.duration;
  if (host == nil || t >= 1.0) {
    [self.link invalidate];
    self.link = nil;
    if (self.completion) {
      self.completion();
    }
    return;
  }
  /* Down and back up, a full list length each way: a constant, fast flick. */
  const CGFloat max_y = MAX(0.0, host.scroll.contentSize.height - host.scroll.bounds.size.height);
  const double u = (t < 0.5) ? t * 2.0 : (1.0 - t) * 2.0;
  host.scroll.contentOffset = CGPointMake(0.0, max_y * u);
}

@end

static SHOutlinerScrollTest *g_scroll_test = nil;
static SHOutlinerHost *g_scroll_host = nil;

bool blender::ed::sharit::outliner_private::ol_selftest_scrolling()
{
  return g_scroll_test != nil;
}

static void ol_log(const char *fmt, ...) ATTR_PRINTF_FORMAT(1, 2);

/** One 6 s scroll down the whole list and back; reports frame times, then calls `done`. */
static void ol_scroll_run(SHOutlinerHost *host, const char *label, void (^done)(void))
{
  g_scroll_host = host;
  g_scroll_test = [[SHOutlinerScrollTest alloc] init];
  g_scroll_test.host = host;
  const std::string what = label;
  stall_sampler_set(true);
  g_scroll_test.completion = ^{
    stall_sampler_set(false);
    std::vector<double> &v = *g_scroll_test.intervals;
    double sum = 0.0, worst = 0.0, worst_at = 0.0, elapsed = 0.0;
    int hitches = 0, stalls = 0;
    for (double ms : v) {
      elapsed += ms;
      sum += ms;
      if (ms > worst) {
        worst = ms;
        worst_at = elapsed - ms;
      }
      if (ms > 8.33 * 1.5) {
        hitches++;
      }
      if (ms > 50.0) {
        stalls++;
      }
    }
    std::vector<double> sorted = v;
    std::sort(sorted.begin(), sorted.end());
    const double p95 = sorted.empty() ? 0.0 : sorted[size_t(sorted.size() * 0.95)];
    const double p99 = sorted.empty() ? 0.0 : sorted[size_t(sorted.size() * 0.99)];
    const double avg = v.empty() ? 0.0 : sum / v.size();
    const double avg_rest = v.size() > 1 ? (sum - worst) / (v.size() - 1) : avg;
    ol_log("[info] scroll %s, 6 s over %zu rows: %zu frames, %.2f ms average (%.2f without the "
           "worst), p95 %.2f, p99 %.2f, worst %.1f ms at %.0f ms in",
           what.c_str(),
           [host rows].size(),
           v.size(),
           avg,
           avg_rest,
           p95,
           p99,
           worst,
           worst_at);
    ol_log("[info]   frames over 12.5 ms (missed at 120 Hz): %d; main-thread stalls over 50 ms: "
           "%d; native row layout worst %.2f ms",
           hitches,
           stalls,
           host.worstLayoutMs);
    /* Measurements, not pass/fail: targets 120 Hz (8.3 ms) and row layout under 4 ms. */
    ol_log("[measure] scroll %s: average frame %s the 120 Hz target; row layout %s the 4 ms "
           "target",
           what.c_str(),
           avg < 8.6 ? "meets" : "misses",
           host.worstLayoutMs < 4.0 ? "meets" : "misses");
    delete g_scroll_test.intervals;
    g_scroll_test = nil;
    done();
  };
  trace("outliner scroll test: %s", what.c_str());
  [g_scroll_test begin];
}
static FILE *g_out = nullptr;
static int g_fail = 0;

static void ol_log(const char *fmt, ...) ATTR_PRINTF_FORMAT(1, 2);
static void ol_log(const char *fmt, ...)
{
  va_list args;
  va_start(args, fmt);
  if (g_out) {
    vfprintf(g_out, fmt, args);
    fputc('\n', g_out);
    fflush(g_out);
  }
  va_end(args);
}

static void ol_check(bool ok, const char *what)
{
  ol_log("%s %s", ok ? "[ok]  " : "[FAIL]", what);
  if (!ok) {
    g_fail++;
  }
}

static void ol_drain(bContext *C)
{
  /* The shared queue runs in the panel module's tick; run it now. */
  ed::sharit::main_loop_tick(C);
}

static void ol_finish()
{
  ol_log(g_fail == 0 ? "[selftest] PASS" : "[selftest] FAIL (%d)", g_fail);
  ol_log("[selftest] done");
  fclose(g_out);
  g_out = nullptr;
}

void blender::ed::sharit::outliner_private::ol_selftest(bContext *C, SHOutlinerHost *host)
{
  const std::string path = documents_dir() + "/run/sharit_outliner_selftest.txt";
  g_out = fopen(path.c_str(), "w");
  g_fail = 0;
  ol_log("[selftest] SHARiT native Outliner prototype");
  /* An undo step holding the test's scene, so the undo checks below never step back past it. */
  [host sk_inRegion:C
                run:[&](SpaceOutliner *) { ED_undo_push(C, "SHARiT Outliner check start"); }];

  /* Open everything: Blender's tree store flag, then a rebuild. */
  [host sk_inRegion:C
                run:[&](SpaceOutliner *so) {
                  outliner_flag_set(*so, TSE_CLOSED, false);
                  ED_region_tag_redraw(CTX_wm_region(C));
                }];
  /* Rebuild now (as the region draw would) so the rows are current. */
  Main *bmain = CTX_data_main(C);
  [host sk_inRegion:C
                run:[&](SpaceOutliner *so) {
                  TreeViewContext tvc;
                  outliner_viewcontext_init(C, &tvc);
                  const auto t0 = std::chrono::steady_clock::now();
                  outliner_build_tree(bmain, tvc.workspace, tvc.scene, tvc.view_layer, so,
                                      CTX_wm_region(C));
                  /* Each open element's place (`te->ys`), as Blender's tree draw sets it: the column
                   * buttons are matched to their rows by it (A10b's second try, 11-27: all at one place). */
                  outliner_set_coordinates(CTX_wm_region(C), so);
                  host.lastBuildTreeMs = std::chrono::duration<double, std::milli>(
                                             std::chrono::steady_clock::now() - t0)
                                             .count();
                  [host setRowsFromTree:so viewLayer:tvc.view_layer scene:tvc.scene];
                }];
  const size_t n = [host rows].size();
  ol_log("[info] rows %zu; Blender tree build %.1f ms; flatten %.2f ms", n, host.lastBuildTreeMs,
         host.lastFlattenMs);
  ol_check(n >= 10000, "10,000 rows or more in the native list");

  /* Selection through the tap path. */
  NSInteger obj_row = -1, coll_row = -1, obj_row2 = -1;
  for (size_t i = 0; i < n; i++) {
    const OutRow &r = [host rows][i];
    if (r.idcode == ID_OB && r.type == TSE_SOME_ID) {
      if (obj_row < 0) {
        obj_row = NSInteger(i);
      }
      else if (obj_row2 < 0 && i > size_t(obj_row) + 150) {
        obj_row2 = NSInteger(i);
      }
    }
    if (r.type == TSE_LAYER_COLLECTION && coll_row < 0 && i > 200) {
      coll_row = NSInteger(i);
    }
  }
  if (obj_row >= 0) {
    Object *ob = reinterpret_cast<Object *>(
        [host rows][size_t(obj_row)].id.id(CTX_data_main(C)));
    [host selectRow:obj_row extend:NO range:NO];
    ol_drain(C);
    ViewLayer *view_layer = CTX_data_view_layer(C);
    BKE_view_layer_synced_ensure(*CTX_data_main(C), CTX_data_scene(C), view_layer);
    Base *base = BKE_view_layer_base_find(view_layer, ob);
    ol_check(base && (base->flag & BASE_SELECTED) && BKE_view_layer_active_object_get(view_layer) == ob,
             "tap selects and activates the object (view layer synced)");
  }
  /* The eye. */
  if (obj_row >= 0) {
    Object *ob = reinterpret_cast<Object *>(
        [host rows][size_t(obj_row)].id.id(CTX_data_main(C)));
    [host sk_eyeChanged:obj_row hidden:YES];
    ol_drain(C);
    ViewLayer *view_layer = CTX_data_view_layer(C);
    Base *base = BKE_view_layer_base_find(view_layer, ob);
    ol_check(base && (base->flag & BASE_HIDDEN), "the eye hides the object");
    [host sk_eyeChanged:obj_row hidden:NO];
    ol_drain(C);
  }
  /* Drag and drop: into another collection, then parenting. */
  if (obj_row >= 0 && coll_row >= 0) {
    Object *ob = reinterpret_cast<Object *>(
        [host rows][size_t(obj_row)].id.id(CTX_data_main(C)));
    LayerCollection *lc = nullptr;
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    if (TreeElement *te = row_element(C, so,
                                                      [host rows][size_t(coll_row)].path))
                    {
                      lc = static_cast<LayerCollection *>(te->directdata);
                    }
                  }];
    [host dropRow:obj_row onto:coll_row];
    ol_drain(C);
    ol_check(lc && BKE_collection_has_object(lc->collection, ob),
             "drop on a collection moves the object there");
    ED_undo_pop(C);
  }
  if (obj_row >= 0 && obj_row2 >= 0) {
    /* Rows may have changed after undo: rebuild first. */
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    TreeViewContext tvc;
                    outliner_viewcontext_init(C, &tvc);
                    outliner_build_tree(bmain, tvc.workspace, tvc.scene, tvc.view_layer, so,
                                        CTX_wm_region(C));
                    /* Each open element's place (`te->ys`), as Blender's tree draw sets it: the column
                     * buttons are matched to their rows by it (A10b's second try, 11-27: all at one place). */
                    outliner_set_coordinates(CTX_wm_region(C), so);
                    [host setRowsFromTree:so viewLayer:tvc.view_layer scene:tvc.scene];
                  }];
    if (size_t(obj_row2) < [host rows].size() && size_t(obj_row) < [host rows].size()) {
      Object *child = reinterpret_cast<Object *>(
        [host rows][size_t(obj_row)].id.id(CTX_data_main(C)));
      Object *parent = reinterpret_cast<Object *>(
        [host rows][size_t(obj_row2)].id.id(CTX_data_main(C)));
      [host dropRow:obj_row onto:obj_row2];
      ol_drain(C);
      ol_check(child && parent && child->parent == parent,
               "drop on an object parents it (Blender's parent_set)");
      ED_undo_pop(C);
    }
  }
  /* Pinch scale. */
  {
    const CGFloat before = [SKTheme rowHeightForTraits:host.traitCollection];
    [host sk_setScale:1.5];
    /* Trait overrides apply at the next trait update; a pinch gets one from its layout pass. */
    [host updateTraitsIfNeeded];
    [host layoutIfNeeded];
    const CGFloat after = [SKTheme rowHeightForTraits:host.traitCollection];
    ol_check(after > before * 1.4, "pinch scale 150% grows the rows");
    [host sk_setScale:1.0];
    [host updateTraitsIfNeeded];
    [host layoutIfNeeded];
  }

  /* Scroll test, asynchronous: Blender's main loop keeps running meanwhile. Twice: right after
   * the edits above (as a user scrolling straight after a change), then after a 1.5 s settle.
   * A main-thread stall during either is sampled (its stack goes to the trace). */
  ol_scroll_run(host, "right after the edits", ^{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     SHOutlinerHost *again = g_scroll_host;
                     if (again == nil) {
                       ol_finish();
                       return;
                     }
                     ol_scroll_run(again, "after a 1.5 s settle", ^{
                       g_scroll_host = nil;
                       ol_finish();
                     });
                   });
  });
}

/** \} */

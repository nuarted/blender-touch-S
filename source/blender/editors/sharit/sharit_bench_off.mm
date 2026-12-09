/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * F6, on or out: the iPad app (`WITH_SHARIT_BENCH` off, `WITH_SHARIT_IPAD` defined) has no test
 * bench and no self-tests: their files are left out of the build (`CMakeLists.txt`), and their
 * entry points, called each turn by the files that are always there, are these no-ops. The bench
 * builds compile the real ones (`sharit_dev_bench.mm`, `sharit_bench.mm`, the `*_check` files).
 *
 * Read from the bench build's objects (12-05): every symbol a bench-only file defines that another
 * file uses. A new one shows as a link error of the iPad build.
 */

#import <UIKit/UIKit.h>

#include "ED_sharit_dev_bench.hh"

#include "sharit_internal.hh"
#include "sharit_outliner_private.hh"
#include "sharit_panels_private.hh"
#include "sharit_touch_layout_private.hh"

namespace blender::ed::sharit {

/* `sharit_dev_bench.mm`: the test bench is not running. */
bool dev_bench_tick()
{
  return false;
}

/* `sharit_bench.mm`. */
void bench_tick(bContext * /*C*/) {}

/* The `*_check` files: nothing is asked of them. */
void dock_check_tick(bContext * /*C*/) {}
void panel_check_tick(bContext * /*C*/) {}
void popups_check_tick(bContext * /*C*/) {}
void style_check_tick(bContext * /*C*/) {}
void workspaces_check_tick(bContext * /*C*/) {}

namespace outliner_private {
void ol_selftest(bContext * /*C*/, SHOutlinerHost * /*host*/) {}
bool ol_selftest_scrolling()
{
  return false;
}
}  // namespace outliner_private

namespace panels_private {
void selftest_poll(bContext * /*C*/) {}
}  // namespace panels_private

namespace touch_layout_private {
void anchor_check_if_asked() {}
void header_request_if_asked(bContext * /*C*/) {}
void mode_measure_if_asked() {}
void modelist_request_if_asked(bContext * /*C*/) {}
void overlap_check_if_asked() {}
void puck_request_if_asked() {}
void shelf_request_if_asked(bContext * /*C*/) {}
void sidebar_request_if_asked(bContext * /*C*/) {}
void touch_mode_check_if_asked() {}
void touch_nav_check_if_asked() {}
void touch_region_check_if_asked() {}
}  // namespace touch_layout_private

}  // namespace blender::ed::sharit

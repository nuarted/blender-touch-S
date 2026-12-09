/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * Development: the test bench's real touches and view list (`sharit_dev_bench.mm`). iOS only.
 */

#pragma once

namespace blender::ed::sharit {

/**
 * Called from the main loop. The first call starts the watcher for the bench's request files
 * (`Documents/sharit_touch_request`, `Documents/sharit_views_request`). True while the bench is
 * in use (a request in the last minute): the script runner then looks for scripts more often.
 */
bool dev_bench_tick();

}  // namespace blender::ed::sharit

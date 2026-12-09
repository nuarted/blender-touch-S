/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#pragma once

/** \file
 * \ingroup edsculpt
 *
 * SHARiT (plan step F6): dense mesh mask filters with the neighbors found once per run. See
 * `sculpt_filter_mask_sharit.cc`.
 */

#include "BLI_index_mask_fwd.hh"

struct Depsgraph;
struct Object;

namespace blender::ed::sculpt_paint::mask::sharit {

/**
 * Runs Mask Filter `filter_type` (0 Smooth, 1 Sharpen, 2 Grow, 3 Shrink: #FilterType) on a dense
 * mesh for `iterations`, with the undo pushes the stock filter makes. False: not handled (another
 * filter type, the off switch, no mask layer); the caller runs the stock code.
 */
bool filter_mesh(const Depsgraph &depsgraph,
                 Object &object,
                 const IndexMask &node_mask,
                 int filter_type,
                 int iterations);

}  // namespace blender::ed::sculpt_paint::mask::sharit

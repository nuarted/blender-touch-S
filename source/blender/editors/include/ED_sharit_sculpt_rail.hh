/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * The SHARiT style's sculpting rail (`editors/sharit/sharit_sculpt_rail.mm`), for code outside
 * that folder.
 */

#pragma once

namespace blender::ed::sharit {

/** The rail is what the SHARiT style shows at the right of the 3D view now. While true, the
 * style's older right-side controls (the subdivision panel) stay hidden. */
bool sculpt_rail_shown();

}  // namespace blender::ed::sharit

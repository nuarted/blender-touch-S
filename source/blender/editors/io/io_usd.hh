/* SPDX-FileCopyrightText: 2019 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#pragma once

/** \file
 * \ingroup editor/io
 */

namespace blender {

struct wmOperatorType;

void WM_OT_usd_export(wmOperatorType *ot);
void WM_OT_usd_import(wmOperatorType *ot);
/** -=S=-: Share as USDZ (`io_usd_share_ios.mm`). */
void WM_OT_usd_share(wmOperatorType *ot);
/** -=S=- (U6): Make USD Instances Real (`io_usd_instances.cc`). */
void WM_OT_usd_instances_make_real(wmOperatorType *ot);
namespace ed::io {
void usd_file_handler_add();
}

}  // namespace blender

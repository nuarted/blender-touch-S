/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup pythonintern
 *
 * SHARiT (iOS): the `_sharit_frame` module (see `bpy_sharit_frame.cc`).
 */

#pragma once

#ifdef WITH_APPLE_CROSSPLATFORM

#  include <Python.h>

namespace blender {

PyObject *BPyInit__sharit_frame();

/** Bench mode (`_sharit_frame.bench`). */
bool BPY_sharit_frame_bench_get();

}  // namespace blender

#endif

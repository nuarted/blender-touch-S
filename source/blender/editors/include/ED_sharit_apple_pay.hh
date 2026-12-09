/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT: Preferences > Donate's Apple Pay sheet (`editors/sharit/sharit_apple_pay.mm`). Only
 * with `WITH_SHARIT_APPLE_PAY`.
 */

#pragma once

#ifdef WITH_SHARIT_APPLE_PAY

namespace blender::ed::sharit::apple_pay {

/** `SHARIT_OT_donate_apple_pay`: its poll is the Donate panel's test for showing the Apple Pay
 * row (configured, and this device can pay). Registered with Preferences' operators. */
void operatortypes();

}  // namespace blender::ed::sharit::apple_pay

#endif

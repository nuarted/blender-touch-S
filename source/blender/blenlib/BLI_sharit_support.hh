/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup bli
 *
 * -=S=-: the words of the way to support it, in one place (the user, 12-07: "I don't want it
 * to say donate. I want it to say buy me coffee ... kind of like on my website ... So it
 * doesn't look like we're begging for money"; their website's button reads "Buy Me Coffee").
 * Preferences' section name (`rna_userdef.cc`; Python reads it back from there,
 * `space_userpref.py`), its button, the Apple Pay sheet and summary (`sharit_apple_pay.mm`).
 * The identifiers (`USER_SECTION_DONATE`, `DONATE`, `sharit.donate_apple_pay`,
 * `SHARIT_DONATE_URL`) stay as they are.
 */

#pragma once

/** The button and the section: what supporting -=S=- is called. */
#define SHARIT_SUPPORT_LABEL "Buy Me Coffee"
/** The Apple Pay way's name (the row and the sheet's title). */
#define SHARIT_SUPPORT_APPLE_PAY_LABEL SHARIT_SUPPORT_LABEL " with Apple Pay"
/** Apple Pay's summary line, before the payee's name ("Coffee for <payee>"). */
#define SHARIT_SUPPORT_SUMMARY_PREFIX "Coffee for "

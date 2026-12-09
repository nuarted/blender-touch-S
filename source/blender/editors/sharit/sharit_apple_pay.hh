/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * SHARiT's Apple Pay donations (`sharit_apple_pay.mm`). Compiled only with
 * `WITH_SHARIT_APPLE_PAY`; Objective-C++ only (blocks).
 */

#pragma once

#ifdef WITH_SHARIT_APPLE_PAY

#  include <string>


namespace blender::ed::sharit::apple_pay {

/** Both of the config's values are set (`sharit_apple_pay_config.hh`). */
bool configured();
/** Configured, and this device can pay with Apple Pay (a card of a network taken, 3-D Secure):
 * only then is the Apple Pay button shown. */
bool available();
/** A donation of `cents` is in the config's range. */
bool amount_allowed(int cents);
/** Shows Apple's sheet for a donation of `cents`; `finished` gets whether it was paid. False
 * (nothing shown) when not available or the amount is out of range. */
bool donate(int cents, void (^finished)(bool paid));

#  ifdef WITH_SHARIT_APPLE_PAY_BENCH
/** Bench only (`WITH_SHARIT_APPLE_PAY_BENCH`). `can_pay`: -1 asks PassKit, 0 or 1 answers for it; `merchant`/`server`: stand
 * in for the config's values (nullptr: the config's own). */
void bench_override(int can_pay, const char *merchant, const char *server, const char *payee);
/** The payment request for `cents`, as JSON (merchant ID, country, currency, networks, 3-D
 * Secure, the total's label and amount). */
std::string bench_request_json(int cents);
/** The authorization step with a stand-in payment: posts it to the server as a real one would
 * be; `answered` gets whether the sheet would show success. */
void bench_authorize(int cents, void (^answered)(bool success));
/** The Apple Pay sheet as shown: JSON (shown, the chosen amount in cents, Apple's button's type
 * and whether it is enabled). */
std::string bench_sheet_json();
#  endif

}  // namespace blender::ed::sharit::apple_pay

#endif

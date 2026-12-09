/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * SHARiT's Apple Pay donations: the one place their settings are kept. Read only when the
 * build has `WITH_SHARIT_APPLE_PAY` (OFF by default; `tools/sharit/donate_server/README.md`
 * says how to turn it on). While the merchant ID, the server's address or the payee is empty,
 * the Apple Pay button stays hidden.
 */

#pragma once

namespace blender::ed::sharit::apple_pay {

/** The merchant ID made in Apple's developer site (`merchant....`). Empty until then. */
inline constexpr const char *k_merchant_id = "";
/** The https address of the donation handler (`tools/sharit/donate_server/handler.mjs`). Empty
 * until it is deployed. */
inline constexpr const char *k_server_url = "";

/** Where the Stripe account is (the payment request's country) and the currency given in. The
 * handler accepts this currency only (`handler.mjs`, `LIMITS`). */
inline constexpr const char *k_country = "US";
inline constexpr const char *k_currency = "USD";

/** The amounts offered, in cents (US dollars), and the range a custom amount may take (the
 * handler's own `LIMITS` must hold them). */
inline constexpr int k_preset_cents[] = {500, 1000, 2500, 5000};
inline constexpr int k_custom_min_cents = 100;
inline constexpr int k_custom_max_cents = 100000;

/** What the Apple Pay sheet names the payment to ("Donation to ..."): the business name the
 * person will see on their card statement, i.e. the Stripe account's statement descriptor. Empty
 * until then. */
inline constexpr const char *k_payee = "";

}  // namespace blender::ed::sharit::apple_pay

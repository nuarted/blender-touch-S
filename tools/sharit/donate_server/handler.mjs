// SPDX-FileCopyrightText: 2026 SHARiT
//
// SPDX-License-Identifier: GPL-2.0-or-later

/**
 * SHARiT's Apple Pay donation handler: turns the payment token the app's Apple Pay sheet gives
 * into a Stripe charge. Host-neutral: one `handle(request, env)` taking a standard `Request`
 * and returning a `Response` (Cloudflare Workers, Deno, Bun, Vercel/Netlify edge functions, or
 * Node 18+ through `server_node.mjs`). No packages: plain `fetch` to Stripe's REST API.
 *
 * The app (`sharit_apple_pay.mm`) POSTs JSON:
 *   { "pk_token": <the PKPaymentToken's paymentData as a UTF-8 string>,
 *     "pk_token_instrument_name": <token.paymentMethod.displayName>,
 *     "pk_token_payment_network": <token.paymentMethod.network>,
 *     "pk_token_transaction_id": <token.transactionIdentifier>,
 *     "amount": <integer, cents>, "currency": "usd" }
 *
 * Stripe's Apple Pay token flow, as their iOS SDK does it (stripe-ios,
 * `StripePayments/Source/API Bindings/STPAPIClient+ApplePay.swift`, `stp_tokenParameters`:
 * `pk_token`, `pk_token_instrument_name`, `pk_token_payment_network`, `pk_token_transaction_id`,
 * posted to `/v1/tokens`), then a PaymentIntent confirmed at once with that card token.
 *
 * The secret key is read from the environment (`STRIPE_SECRET_KEY`); it is never in the app.
 * Answers 200 `{"status": "succeeded", "id": ...}` or 4xx/5xx `{"error": ...}`; the app shows
 * success or failure in the Apple Pay sheet from that.
 */

const STRIPE_API = "https://api.stripe.com/v1";

/** What a donation may be (cents): the app's presets and custom field stay inside this. */
export const LIMITS = { currency: "usd", min: 100, max: 100000 };

function json(status, body) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function form(params) {
  const body = new URLSearchParams();
  for (const [key, value] of Object.entries(params)) {
    if (value !== undefined && value !== null && value !== "") {
      body.append(key, String(value));
    }
  }
  return body;
}

async function stripe(path, params, secretKey, idempotencyKey, fetchImpl) {
  const headers = {
    authorization: `Bearer ${secretKey}`,
    "content-type": "application/x-www-form-urlencoded",
  };
  if (idempotencyKey) {
    headers["idempotency-key"] = idempotencyKey;
  }
  const response = await fetchImpl(`${STRIPE_API}${path}`, {
    method: "POST",
    headers,
    body: form(params).toString(),
  });
  const data = await response.json().catch(() => ({}));
  return { ok: response.ok, status: response.status, data };
}

/** The donation request, checked; or a string saying what is wrong. */
export function parseDonation(body) {
  if (body === null || typeof body !== "object") {
    return "the body is not a JSON object";
  }
  const { pk_token, amount, currency } = body;
  if (typeof pk_token !== "string" || pk_token.length === 0) {
    return "no pk_token";
  }
  if (!Number.isInteger(amount) || amount < LIMITS.min || amount > LIMITS.max) {
    return `amount must be whole cents from ${LIMITS.min} to ${LIMITS.max}`;
  }
  if (currency !== LIMITS.currency) {
    return `currency must be ${LIMITS.currency}`;
  }
  return {
    pk_token,
    pk_token_instrument_name: body.pk_token_instrument_name,
    pk_token_payment_network: body.pk_token_payment_network,
    pk_token_transaction_id: body.pk_token_transaction_id,
    amount,
    currency,
  };
}

/**
 * `env.STRIPE_SECRET_KEY`: the secret key (Stripe Dashboard > Developers > API keys).
 * `env.fetch`: for tests only (a stand-in for Stripe); the global `fetch` otherwise.
 */
export async function handle(request, env = {}) {
  if (request.method !== "POST") {
    return json(405, { error: "POST only" });
  }
  const secretKey = env.STRIPE_SECRET_KEY;
  if (!secretKey) {
    return json(500, { error: "the server has no STRIPE_SECRET_KEY" });
  }
  const fetchImpl = env.fetch || fetch;
  const donation = parseDonation(await request.json().catch(() => null));
  if (typeof donation === "string") {
    return json(400, { error: donation });
  }
  // One charge per Apple Pay transaction, even if the app's request is sent twice.
  const once = donation.pk_token_transaction_id || undefined;

  const token = await stripe(
    "/tokens",
    {
      pk_token: donation.pk_token,
      pk_token_instrument_name: donation.pk_token_instrument_name,
      pk_token_payment_network: donation.pk_token_payment_network,
      pk_token_transaction_id: donation.pk_token_transaction_id,
    },
    secretKey,
    once && `sharit-token-${once}`,
    fetchImpl,
  );
  if (!token.ok || !token.data.id) {
    return json(402, { error: token.data.error?.message || "Stripe refused the Apple Pay token" });
  }

  const intent = await stripe(
    "/payment_intents",
    {
      amount: donation.amount,
      currency: donation.currency,
      confirm: "true",
      "payment_method_types[]": "card",
      "payment_method_data[type]": "card",
      "payment_method_data[card][token]": token.data.id,
      // Apple Pay authenticates the payer on the device; a further step (3-D Secure in a web
      // page) cannot be shown here, so such a payment fails instead of hanging.
      error_on_requires_action: "true",
      description: "Donation to SHARiT",
    },
    secretKey,
    once && `sharit-intent-${once}`,
    fetchImpl,
  );
  if (!intent.ok || intent.data.status !== "succeeded") {
    return json(402, {
      error: intent.data.error?.message || `the payment is ${intent.data.status || "not made"}`,
    });
  }
  return json(200, { status: "succeeded", id: intent.data.id });
}

export default { fetch: handle };

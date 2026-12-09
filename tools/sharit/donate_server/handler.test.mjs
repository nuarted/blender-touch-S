// SPDX-FileCopyrightText: 2026 SHARiT
//
// SPDX-License-Identifier: GPL-2.0-or-later

// `node --test tools/sharit/donate_server/` (Node 18+, no packages, no network: Stripe is a
// stand-in that records what it was sent).

import assert from "node:assert/strict";
import test from "node:test";
import { handle } from "./handler.mjs";

const DONATION = {
  pk_token: '{"data":"abc","header":{},"signature":"s","version":"EC_v1"}',
  pk_token_instrument_name: "Visa 1234",
  pk_token_payment_network: "Visa",
  pk_token_transaction_id: "T-1",
  amount: 1000,
  currency: "usd",
};

function fakeStripe(answers) {
  const seen = [];
  const fetchImpl = async (url, init) => {
    seen.push({ url, headers: init.headers, body: new URLSearchParams(init.body) });
    const [status, body] = answers.shift();
    return new Response(JSON.stringify(body), { status });
  };
  return { seen, fetchImpl };
}

function post(body) {
  return new Request("https://donate.example/", { method: "POST", body: JSON.stringify(body) });
}

test("a token becomes a confirmed PaymentIntent, as Stripe's iOS SDK flow", async () => {
  const { seen, fetchImpl } = fakeStripe([
    [200, { id: "tok_1" }],
    [200, { id: "pi_1", status: "succeeded" }],
  ]);
  const response = await handle(post(DONATION), { STRIPE_SECRET_KEY: "sk_test_x", fetch: fetchImpl });
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { status: "succeeded", id: "pi_1" });

  assert.equal(seen[0].url, "https://api.stripe.com/v1/tokens");
  assert.equal(seen[0].headers.authorization, "Bearer sk_test_x");
  assert.equal(seen[0].body.get("pk_token"), DONATION.pk_token);
  assert.equal(seen[0].body.get("pk_token_instrument_name"), "Visa 1234");
  assert.equal(seen[0].body.get("pk_token_payment_network"), "Visa");
  assert.equal(seen[0].body.get("pk_token_transaction_id"), "T-1");

  assert.equal(seen[1].url, "https://api.stripe.com/v1/payment_intents");
  assert.equal(seen[1].body.get("amount"), "1000");
  assert.equal(seen[1].body.get("currency"), "usd");
  assert.equal(seen[1].body.get("confirm"), "true");
  assert.equal(seen[1].body.get("payment_method_data[type]"), "card");
  assert.equal(seen[1].body.get("payment_method_data[card][token]"), "tok_1");
  assert.equal(seen[1].headers["idempotency-key"], "sharit-intent-T-1");
});

test("a refused token or payment is a failure the app can show", async () => {
  let stripe = fakeStripe([[402, { error: { message: "Your card was declined." } }]]);
  let response = await handle(post(DONATION), { STRIPE_SECRET_KEY: "sk", fetch: stripe.fetchImpl });
  assert.equal(response.status, 402);
  assert.equal((await response.json()).error, "Your card was declined.");

  stripe = fakeStripe([[200, { id: "tok_1" }], [200, { id: "pi_1", status: "requires_action" }]]);
  response = await handle(post(DONATION), { STRIPE_SECRET_KEY: "sk", fetch: stripe.fetchImpl });
  assert.equal(response.status, 402);
});

test("bad requests and a missing key never reach Stripe", async () => {
  const stripe = fakeStripe([]);
  const env = { STRIPE_SECRET_KEY: "sk", fetch: stripe.fetchImpl };
  for (const bad of [
    { ...DONATION, amount: 50 },
    { ...DONATION, amount: 10.5 },
    { ...DONATION, amount: 1000001 },
    { ...DONATION, currency: "eur" },
    { ...DONATION, pk_token: "" },
  ]) {
    assert.equal((await handle(post(bad), env)).status, 400, JSON.stringify(bad));
  }
  assert.equal((await handle(new Request("https://d/"), env)).status, 405);
  assert.equal((await handle(post(DONATION), { fetch: stripe.fetchImpl })).status, 500);
  assert.equal(stripe.seen.length, 0);
});

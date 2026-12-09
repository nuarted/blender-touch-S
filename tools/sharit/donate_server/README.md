# SHARiT's Apple Pay donations: turning them on

SHARiT's main way to give is the Donate button in Preferences, which opens SHARiT's Stripe
Payment Link in Safari. It works today and needs nothing here.

This folder is the **second** way, an Apple Pay sheet inside the app. It is built in only when
the CMake option `WITH_SHARIT_APPLE_PAY` is ON (OFF by default: then nothing of it, not even
PassKit, is in the app). It needs things only the project's owner can do, in this order.

## 1. Join the paid Apple Developer Program

Apple Pay in an app needs the paid program (a free account cannot sign the Apple Pay
entitlement). developer.apple.com/programs.

## 2. Create a merchant ID

developer.apple.com > Certificates, Identifiers & Profiles > Identifiers > "+" > Merchant IDs.
Name it like `merchant.<your reverse domain>.sharit`. Then open SHARiT's App ID there and turn
on the Apple Pay Payment Processing capability with this merchant ID.

## 3. Get Stripe's Apple Pay certificate

1. Stripe Dashboard > Settings > Payment methods > Apple Pay > "Add new application" (iOS
   certificate): Stripe gives a **CSR** file. Download it.
2. developer.apple.com > your merchant ID > "Apple Pay Payment Processing Certificate" >
   Create Certificate: upload Stripe's CSR. Apple gives a `.cer` file.
3. Back in Stripe's Dashboard, upload that `.cer`.

Stripe can now decrypt the payment tokens Apple Pay makes for this merchant ID.

## 4. Deploy the handler with the secret key

`handler.mjs` is one function, `handle(request, env)`, on standard `Request`/`Response`; it uses
only `fetch`. Host it anywhere that runs JavaScript over HTTPS, with the environment variable
`STRIPE_SECRET_KEY` set to the Stripe **secret** key (Dashboard > Developers > API keys). The
key lives only there, never in the app.

- Cloudflare Workers: `handler.mjs` is a Worker as it is (`export default { fetch }`); set the
  key with `wrangler secret put STRIPE_SECRET_KEY`.
- Deno (Deno Deploy): `Deno.serve((req) => handle(req, Deno.env.toObject()))`.
- Node 18+: `STRIPE_SECRET_KEY=sk_live_... node server_node.mjs`, behind HTTPS.

Check it with Stripe's **test** key first (`sk_test_...`) and a test card in Apple Pay's
sandbox. `node --test tools/sharit/donate_server/` runs the handler's own tests (no network,
no key).

## 5. Fill in the three values

In `source/blender/editors/sharit/sharit_apple_pay_config.hh`:
- `k_merchant_id`: the merchant ID from step 2;
- `k_server_url`: the handler's https address from step 4;
- `k_payee`: set it to your Stripe statement descriptor (Stripe Dashboard > Settings > Public
  details). The Apple Pay sheet says "Donation to" this name, and it is what the person sees on
  their card statement.

While any of the three is empty the Apple Pay button stays hidden, even with the option on. The amounts
offered (presets and the custom amount's range, US dollars) are in the same file.

## 6. Add the entitlement

In `release/ios/entitlements.plist` (the file the iOS build signs with,
`build_files/cmake/platform/platform_apple.cmake`: `CODE_SIGN_ENTITLEMENTS`), add:

```xml
<key>com.apple.developer.in-app-payments</key>
<array>
  <string>merchant.your.merchant.id</string>
</array>
```

with the merchant ID from step 2. Do not add it before step 1: a free account cannot sign it,
and the build would fail.

## 7. Switch the CMake option on

`cmake -DWITH_SHARIT_APPLE_PAY=ON <build folder>`

## 8. Rebuild

Build and install as usual. In Preferences > Donate, on a device with a card in Wallet, the
Apple Pay button now shows.

## What the app sends

`POST <server URL>`, JSON: `pk_token` (the Apple Pay token's payment data, as text),
`pk_token_instrument_name`, `pk_token_payment_network`, `pk_token_transaction_id` (the names
Stripe's own iOS SDK uses), `amount` (whole cents) and `currency` (`"usd"`). The handler makes
a Stripe token from it (`/v1/tokens`), then a PaymentIntent confirmed at once
(`/v1/payment_intents`). The answer (200, or an error) is what the Apple Pay sheet shows.

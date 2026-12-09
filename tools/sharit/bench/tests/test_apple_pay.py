# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Preferences > Donate's Apple Pay way (compiled only with WITH_SHARIT_APPLE_PAY).

From the sources:
- `space_userpref.py`, `USERPREF_PT_donate`: the row "Buy Me Coffee with Apple Pay..." (the words: `BLI_sharit_support.hh`, 12-07) shows only when
  `bpy.ops.sharit.donate_apple_pay.poll()` says yes; `sharit_apple_pay.mm`: that poll is
  `available()`: both config values set (`sharit_apple_pay_config.hh`) and PassKit's
  `+[PKPaymentAuthorizationController canMakePaymentsUsingNetworks:capabilities:]` yes.
- Apple's PassKit (`PKPaymentRequest.h`): the request names the merchant ID, country, currency,
  the networks taken and `PKMerchantCapability3DS`; the summary's last item is the total.
- `tools/sharit/donate_server/handler.mjs`: the body posted on authorization (the token's fields
  as Stripe's iOS SDK names them, `amount` in cents, `currency` "usd").

Which build this is decides what each test can see: an iPad-like build (the option OFF) has
none of it; the bench's Apple Pay build (WITH_SHARIT_APPLE_PAY and WITH_SHARIT_APPLE_PAY_BENCH)
has the `_sharit_frame.apple_pay_*` stand-ins. Tests whose names say "stood in" make PassKit's
canMakePayments answer yes (the Mac bench, with a free account and no entitlement, says no).

What the bench cannot prove: Apple's real payment sheet, a real payment, and the
in-app-payments entitlement. Those wait for the user's own test once the paid account exists.
"""

import http.server
import json
import os
import subprocess
import threading
import time

import bench
import prefs_steps as prefs

MERCHANT = "merchant.sharit.bench-test"
SERVER = "https://donate.sharit-bench.invalid/donate"
PAYEE = "BENCH TEST PAYEE"

BUILT = ("try:\n"
         "    bpy.ops.sharit.donate_apple_pay.poll()\n"
         "    result = True\n"
         "except AttributeError:\n"
         "    result = False\n")
STAND_INS = "import _sharit_frame\nresult = hasattr(_sharit_frame, 'apple_pay_stand_in')\n"
REDRAW = ("for w in bpy.context.window_manager.windows:\n"
          "    for a in w.screen.areas:\n"
          "        a.tag_redraw()\n")
SECTION = "result = bpy.context.preferences.active_section"


def _stand_in(b, can_pay, merchant=MERCHANT, server=SERVER, payee=PAYEE):
    b.py("import _sharit_frame\n_sharit_frame.apple_pay_stand_in(%d, %r, %r, %r)\n%s"
         % (can_pay, merchant, server, payee, REDRAW))


def _stand_in_off(b):
    if b.py(STAND_INS):
        b.py("import _sharit_frame\n_sharit_frame.apple_pay_stand_in(-1, None, None)\n" + REDRAW)


def _request(b, cents):
    return json.loads(b.py("import _sharit_frame\nresult = _sharit_frame.apple_pay_request(%d)\n"
                           % cents))


def _sheet(b):
    return json.loads(b.py("import _sharit_frame\nresult = _sharit_frame.apple_pay_sheet()\n"))


def _buttons(b):
    return [but for block in b.blender_ui() for but in block.get("buttons", [])]


def _row(b):
    found = [but for but in _buttons(b) if but.get("op") == "sharit.donate_apple_pay"]
    return found[0] if found else None


def _donate_button(b):
    found = [but for but in _buttons(b)
             if but.get("op") == "wm.url_open" and but.get("text") == "Buy Me Coffee"]
    return found[0] if found else None


def _tap(b, but):
    x, y, w, h = but["f"]
    b.tap((x + w / 2.0, y + h / 2.0), settle=0.6)


def _open_donate(b):
    # (Blender's own panel, opened by script: native in the sheet since 12-07, its own test.)
    prefs.open_blender_by_script(b, "DONATE")
    b.wait_until(lambda: _donate_button(b), timeout=6.0, what="the Donate panel")
    time.sleep(0.5)


def _close(b):
    prefs.close_blender(b)


def _binary():
    return os.path.join(bench.APP, "Wrapper", "Blender%s.app" % bench._SUFFIX, "Blender")


def test_without_the_option_nothing_of_apple_pay_is_in_the_app(b):
    """Option OFF (the iPad's build): no operator, no row, and PassKit not linked. On the
    bench's Apple Pay build it checks the other side: built in, and PassKit linked."""
    b.reset()
    built = b.py(BUILT)
    links = subprocess.run(["otool", "-L", _binary()], capture_output=True, text=True).stdout
    passkit = "PassKit.framework" in links
    assert passkit == built, "PassKit linked: %s, Apple Pay built in: %s" % (passkit, built)
    if built:
        return
    section = b.py(SECTION)
    try:
        _open_donate(b)
        assert _row(b) is None, "an Apple Pay row in a build without Apple Pay"
        _close(b)
    finally:
        b.py("bpy.context.preferences.active_section = %r\n" % section)


def test_with_its_values_empty_the_apple_pay_row_is_hidden(b):
    """The shipped config (merchant ID, server and payee empty), no stand-in: no row."""
    b.reset()
    if not b.py(BUILT):
        return  # (Nothing to show in a build without it; the test above covers that build.)
    _stand_in_off(b)
    section = b.py(SECTION)
    try:
        assert b.py("result = bpy.ops.sharit.donate_apple_pay.poll()") is False
        _open_donate(b)
        assert _row(b) is None, "an Apple Pay row with the config's values empty"
        _close(b)
    finally:
        b.py("bpy.context.preferences.active_section = %r\n" % section)


def test_with_the_payee_empty_the_apple_pay_row_is_hidden(b):
    """The merchant ID and server set, the payee (the third setting) empty, and the device able
    to pay: still no row, as the shipped config's empty payee must keep it hidden."""
    b.reset()
    if not b.py(STAND_INS):
        return  # (Bench builds with the stand-ins only.)
    section = b.py(SECTION)
    try:
        _stand_in(b, 1, payee="")
        assert b.py("result = bpy.ops.sharit.donate_apple_pay.poll()") is False
        _open_donate(b)
        assert _row(b) is None, "an Apple Pay row with the payee empty"
        _close(b)
        _stand_in(b, 1)
        assert b.py("result = bpy.ops.sharit.donate_apple_pay.poll()") is True
    finally:
        _stand_in_off(b)
        b.py("bpy.context.preferences.active_section = %r\n" % section)


def test_with_its_values_set_the_row_follows_the_real_can_make_payments(b):
    """No canMakePayments stand-in: the values set, PassKit's own answer decides. On the Mac
    bench (free account, no entitlement) it says no, and the row must stay hidden."""
    b.reset()
    if not b.py(STAND_INS):
        return
    section = b.py(SECTION)
    try:
        _stand_in(b, -1)
        request = _request(b, 1000)
        _open_donate(b)
        assert (_row(b) is not None) == request["device_can_pay"], \
            "row shown: %s, PassKit's canMakePayments: %s" % (_row(b) is not None,
                                                             request["device_can_pay"])
        print("    PassKit's canMakePayments on this bench: %s" % request["device_can_pay"])
        _close(b)
    finally:
        _stand_in_off(b)
        b.py("bpy.context.preferences.active_section = %r\n" % section)


def test_with_can_make_payments_stood_in_the_row_opens_the_sheet_with_apples_donate_button(b):
    b.reset()
    if not b.py(STAND_INS):
        return
    section = b.py(SECTION)
    try:
        _stand_in(b, 1)
        _open_donate(b)
        b.wait_until(lambda: _row(b), timeout=4.0, what="the Apple Pay row")
        assert "Apple Pay" in _row(b)["text"], _row(b)
        _tap(b, _row(b))
        # (`shown=False`: the bench's view walk clips the sheet to the Preferences window's frame
        # as it reads it, (0, 0) and not where UIKit draws it, so its lower part reads as hidden;
        # the tap below shows Apple's button is reached.)
        b.wait_until(lambda: b.find(cls="PKPaymentButton", shown=False), timeout=5.0,
                     what="Apple's button in the sheet")
        button = b.find(cls="PKPaymentButton", shown=False)[0]
        amounts = b.find(ident="applepay.amounts", shown=False)[0]
        amount = b.find(ident="applepay.amount", shown=False)[0]
        # The amount stands before the choice and Apple's button directly under the choice.
        ax, ay, aw, ah = amount.frame
        cx, cy, cw, ch = amounts.frame
        bx, by, bw, bh = button.frame
        assert ay + ah <= cy and cy + ch <= by, (amount.frame, amounts.frame, button.frame)
        # (Directly: the stack's spacing, no room for anything between.)
        assert by - (cy + ch) <= 24.0, "a gap of %.0f points before Apple's button" % (by - cy - ch)
        sheet = _sheet(b)
        assert sheet["shown"] and sheet["button_type"] == "tip", sheet
        assert sheet["cents"] == 1000 and sheet["button_enabled"], sheet
        # A preset: $25 (the third of the config's four, then Other).
        _tap_segment = lambda i, n: b.tap((cx + cw * (i + 0.5) / n, cy + ch / 2.0), settle=0.4)
        _tap_segment(2, 5)
        b.wait_until(lambda: _sheet(b)["cents"] == 2500, what="the $25 preset chosen")
        # The payment request for that amount, as PassKit gets it.
        request = _request(b, _sheet(b)["cents"])
        assert request["merchant_id"] == MERCHANT, request
        assert request["country"] == "US" and request["currency"] == "USD", request
        assert set(request["networks"]) == {"Visa", "MasterCard", "AmEx", "Discover"}, request
        assert request["three_d_secure"] is True, request
        assert request["total"] == "25" and request["total_label"] == "Coffee for " + PAYEE, request
        # A tap on Apple's button reaches it (PassKit then shows nothing on the Mac bench: no
        # entitlement; the real Apple Pay sheet is the user's own test).
        b.tap((bx + bw / 2.0, by + bh / 2.0), settle=1.0)
        b.wait_until(lambda: _sheet(b)["pay_taps"] == 1, timeout=3.0, what="the tap on Apple's button")
        # Cancel: the bar button at the leading end of the sheet's bar (UIKit's floating bar
        # gives its view no label or identifier of the item's).
        sx, sy, sw, sh = b.find(ident="applepay.sheet", shown=False)[0].frame
        cancel = [v for v in b.find(cls="_UIButtonBarButton", shown=False)
                  if sx <= v.frame[0] < sx + sw / 2.0 and sy <= v.frame[1] < sy + 64.0]
        assert cancel, "no Cancel in the sheet's bar"
        b.tap(cancel[0])
        b.wait_until(lambda: not b.find(cls="PKPaymentButton", shown=False), timeout=4.0,
                     what="the sheet closed by Cancel")
        _close(b)
    finally:
        _stand_in_off(b)
        b.py("bpy.context.preferences.active_section = %r\n" % section)


class _Server(http.server.BaseHTTPRequestHandler):
    answers = []
    seen = []

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        _Server.seen.append((self.path, self.headers.get("Content-Type"), json.loads(body)))
        status, answer = _Server.answers.pop(0)
        data = json.dumps(answer).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


def test_with_can_make_payments_stood_in_an_authorization_posts_the_token_to_the_server(b):
    """The authorization step with a stand-in payment (PassKit's PKPayment answering as Apple's
    sheet would) posts to a local test server; its 200 shows success, its 402 failure."""
    b.reset()
    if not b.py(STAND_INS):
        return
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Server)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = "http://127.0.0.1:%d/donate" % server.server_port
    _Server.seen.clear()
    _Server.answers[:] = [(200, {"status": "succeeded", "id": "pi_test"}),
                          (402, {"error": "Your card was declined."})]
    answer = "import _sharit_frame\nresult = _sharit_frame.apple_pay_answer()\n"
    start = time.time()
    try:
        _stand_in(b, 1, server=url)
        print("    stand-in at %.1f s" % (time.time() - start))
        b.py("import _sharit_frame\n_sharit_frame.apple_pay_authorize(1000)\n")
        b.wait_until(lambda: b.py(answer) is not None, timeout=10.0, what="the server's answer")
        print("    first answer at %.1f s" % (time.time() - start))
        assert b.py(answer) is True, "a 200 from the server did not show success"
        path, kind, body = _Server.seen[0]
        assert path == "/donate" and kind == "application/json", (path, kind)
        assert body == {"pk_token": '{"version":"EC_v1","data":"bench"}',
                        "pk_token_instrument_name": "Visa 4242",
                        "pk_token_payment_network": "Visa",
                        "pk_token_transaction_id": "SHARIT-BENCH-TRANSACTION",
                        "amount": 1000, "currency": "usd"}, body
        b.py("import _sharit_frame\n_sharit_frame.apple_pay_authorize(500)\n")
        b.wait_until(lambda: b.py(answer) is not None, timeout=10.0, what="the server's answer")
        print("    second answer at %.1f s" % (time.time() - start))
        assert b.py(answer) is False, "a 402 from the server did not show failure"
        assert _Server.seen[1][2]["amount"] == 500
    finally:
        server.shutdown()
        _stand_in_off(b)
        print("    done at %.1f s" % (time.time() - start))

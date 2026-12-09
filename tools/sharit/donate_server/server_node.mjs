// SPDX-FileCopyrightText: 2026 SHARiT
//
// SPDX-License-Identifier: GPL-2.0-or-later

/**
 * `handler.mjs` as a plain Node server (Node 18 or newer: `fetch`, `Request` and `Response`
 * are built in; no packages):
 *
 *   STRIPE_SECRET_KEY=sk_live_... PORT=8787 node server_node.mjs
 *
 * Put it behind HTTPS (the host's own TLS, or a reverse proxy): the app only posts to https.
 */

import http from "node:http";
import { handle } from "./handler.mjs";

const port = Number(process.env.PORT || 8787);

http
  .createServer(async (req, res) => {
    const chunks = [];
    for await (const chunk of req) {
      chunks.push(chunk);
    }
    const request = new Request(`http://localhost${req.url}`, {
      method: req.method,
      headers: req.headers,
      body: req.method === "POST" ? Buffer.concat(chunks) : undefined,
    });
    const response = await handle(request, { STRIPE_SECRET_KEY: process.env.STRIPE_SECRET_KEY });
    res.writeHead(response.status, Object.fromEntries(response.headers));
    res.end(await response.text());
  })
  .listen(port, () => console.log(`SHARiT donation handler on port ${port}`));

"use strict";

// The offline service worker core serves (PhoenixKit.Offline.worker_script/0:
// priv/static/assets/phoenix_kit_offline_sw.js, then Etcher's worker): who it
// keeps copies for, kept pages, offline downloads answered whatever the file
// token, the fallback to Etcher's kept pages, and Etcher's listener leaving
// alone what core's part answered. The script is assembled from offline.ex's
// own template, so the wrapper is what runs here.
//
// Run: mix test.js

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const ROOT = path.join(__dirname, "..", "..");
const ORIGIN = "http://localhost";
const U1 = "019a0000-0000-7000-8000-000000000001";
const U2 = "019a0000-0000-7000-8000-000000000002";
const FILE = "019b1111-2222-7333-8444-555566667777";

function etcherWorker() {
  for (const p of ["deps/etcher/priv/static/etcher-offline-sw.js", "../etcher/priv/static/etcher-offline-sw.js"]) {
    const f = path.join(ROOT, p);
    if (fs.existsSync(f)) return fs.readFileSync(f, "utf8");
  }
  throw new Error("Etcher's worker not found (mix deps.get)");
}

function script() {
  const ex = fs.readFileSync(path.join(ROOT, "lib/phoenix_kit/offline.ex"), "utf8");
  const start = ex.indexOf("  def worker_script do");
  const open = ex.indexOf('"""\n', start) + 4;
  const close = ex.indexOf('    """', open);
  const body = ex.slice(open, close).split("\n").map((l) => l.replace(/^    /, "")).join("\n");
  const core = fs.readFileSync(path.join(ROOT, "priv/static/assets/phoenix_kit_offline_sw.js"), "utf8");
  return body
    .replace("#{prefix}", JSON.stringify("/phoenix_kit"))
    .replace("#{@worker_core}", () => core)
    .replace("#{etcher_worker()}", () => etcherWorker());
}

// ── a fake worker global ────────────────────────────────────────────────────

function cacheStorage() {
  const all = new Map();
  const keyOf = (r) => (typeof r === "string" ? new URL(r, ORIGIN).href : r.url);
  function cache() {
    const m = new Map(), requests = new Map();
    return {
      m,
      put: async (r, res) => {
        // Cache.put can fail even after a successful fetch.
        if (res.headers.get("vary") === "*") throw new TypeError("Vary: *");
        await res.clone().arrayBuffer();
        requests.set(keyOf(r), typeof r === "string" ? new Request(keyOf(r)) : r.clone());
        m.set(keyOf(r), res.clone());
      },
      match: async (r, o) => {
        const k = keyOf(r);
        if (m.has(k)) return m.get(k).clone();
        if (o && o.ignoreSearch) {
          const base = k.split("?")[0];
          for (const [kk, v] of m) if (kk.split("?")[0] === base) return v.clone();
        }
        return undefined;
      },
      keys: async () => Array.from(m.keys(), (u) => requests.get(u).clone()),
      delete: async (r) => m.delete(keyOf(r)),
    };
  }
  return {
    all,
    open: async (n) => { if (!all.has(n)) all.set(n, cache()); return all.get(n); },
    keys: async () => Array.from(all.keys()),
    delete: async (n) => all.delete(n),
    match: async (r) => { for (const c of all.values()) { const hit = await c.match(r); if (hit) return hit; } },
  };
}

function boot(opts) {
  opts = opts || {};
  const listeners = {};
  const caches = opts.caches || cacheStorage();
  const net = { online: true, calls: [], handler: null };
  const self = {
    location: { origin: ORIGIN },
    addEventListener(type, fn) { (listeners[type] = listeners[type] || []).push(fn); },
    skipWaiting() {},
    clients: { claim: () => Promise.resolve() },
  };
  const fetch = async (req) => {
    const url = typeof req === "string" ? req : req.url;
    net.calls.push(url);
    if (!net.online) throw new TypeError("Failed to fetch");
    if (net.handler) return net.handler(url, req);
    return new Response("net:" + url, { status: 200, headers: { "content-type": "text/plain" } });
  };
  // `fastChecks`: the worker's wait for the tab's check answer runs out at
  // once (a test of no answer need not wait ten seconds).
  const timer = opts.fastChecks ? (fn, ms) => setTimeout(fn, ms === 10000 ? 0 : ms) : setTimeout;
  const ctx = { self, caches, fetch, AbortController, Response, Request, Headers, URL, Promise, Set, Map, JSON, String, Array, Error, TypeError, setTimeout: timer, clearTimeout, console };
  vm.createContext(ctx);
  vm.runInContext(script(), ctx);
  async function dispatch(url, mode, destination) {
    let responded = null, count = 0;
    const event = {
      request: new Request(new URL(url, ORIGIN).href, { method: "GET" }),
      respondWith(p) { if (++count > 1) throw new Error("InvalidStateError: answered twice"); responded = p; },
      waitUntil() {},
    };
    Object.defineProperty(event.request, "mode", { value: mode || "no-cors" });
    Object.defineProperty(event.request, "destination", { value: destination || "" });
    for (const fn of listeners.fetch) fn.call(self, event);
    return { answered: !!responded, ours: !!event.__pkAnswered, response: responded ? await responded : null, count };
  }
  // The page that posts `data`. A check the worker asks of it is answered
  // by `w.tab` (null: no answer), as the tab would after reading the page.
  async function message(data, source) {
    const replies = [];
    const waits = [];
    source = source || { id: "tab-1" };
    source.postMessage = (m) => {
      const msg = JSON.parse(JSON.stringify(m)); // out of the worker's realm
      if (msg.type !== "pk-offline:check") return replies.push(msg);
      w.checks.push(msg);
      const answer = w.tab(msg);
      if (answer) setTimeout(() => deliver(Object.assign({ type: "pk-offline:checked", check: msg.check }, answer)), 0);
    };
    const deliver = (d, from) => {
      for (const fn of listeners.message) fn({ data: d, source: from || source, waitUntil: (p) => waits.push(p) });
    };
    deliver(data);
    for (let n = -1; n !== waits.length;) { n = waits.length; await Promise.all(waits); }
    return replies;
  }
  const page = (who) => (url) => new Response("<html><head><title>p</title></head><body>" + url + "</body></html>", {
    status: 200, headers: { "content-type": "text/html", "x-pk-user": who },
  });
  // A page for a test that calls the listener itself: it answers checks
  // through `w.tab` and hands everything else to `onReply`.
  const tabSource = (onReply) => {
    const source = { id: "tab-1" };
    source.postMessage = (m) => {
      if (m.type !== "pk-offline:check") return onReply(m);
      const answer = w.tab(JSON.parse(JSON.stringify(m)));
      if (answer) setTimeout(() => listeners.message.forEach((fn) => fn({ data: Object.assign({ type: "pk-offline:checked", check: m.check }, answer), source, waitUntil() {} })), 0);
    };
    return source;
  };
  const w = { self, caches, net, dispatch, message, page, listeners, tab: fixtureTab, checks: [], tabSource };
  return w;
}

// Stands in for the tab, which reads the page with the browser's own parser
// (inert template, `check` in phoenix_kit.js): the fixtures here are plain tags,
// so a simple match finds what the browser would.
function fixtureTab(m) {
  const files = [], marked = [], inline = [];
  const html = m.html.replace(/<!--[\s\S]*?-->/g, "");
  for (const t of html.matchAll(/<(script|link)\b([^>]*)>/gi)) {
    const attrs = t[2], mark = /data-pk-offline-required/.test(attrs);
    if (t[1].toLowerCase() === "link" && !mark && !/rel="stylesheet"/.test(attrs)) continue;
    const src = /\s(?:src|href)="([^"]*)"/.exec(attrs);
    if (!src) continue;
    const url = new URL(src[1].replace(/&amp;/g, "&"), m.url).href.split("#")[0];
    files.push(url);
    if (mark) marked.push(url);
  }
  for (const t of html.matchAll(/<script>([\s\S]*?)<\/script>/gi)) if (t[1].includes("PHOENIX_KIT_LIBS")) inline.push(t[1]);
  return { files, marked, inline };
}

async function packFile(caches, user, variant, v) {
  const c = await caches.open("pk-pack:" + user + ":folder-1");
  await c.put(ORIGIN + "/__pk_file__/" + FILE + "/" + variant, new Response("bytes:" + variant + ":" + v, { headers: { "x-pk-v": v } }));
}

// ── tests ───────────────────────────────────────────────────────────────────

test("both listeners are there, core's first", () => {
  const w = boot();
  assert.equal(w.listeners.fetch.length, 2);
  assert.match(script(), /PhoenixKit's offline service worker[\s\S]*Etcher's offline service worker/);
});

test("Etcher's cache name is the one core's part falls back to", () => {
  const core = fs.readFileSync(path.join(ROOT, "priv/static/assets/phoenix_kit_offline_sw.js"), "utf8");
  const ours = core.match(/var ETCHER_CACHE = "([^"]+)"/)[1];
  const theirs = etcherWorker().match(/var CACHE = "([^"]+)"/)[1];
  assert.equal(ours, theirs);
});

test("the person comes from the network's pages; anon forgets them", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  assert.deepEqual(await w.message({ type: "pk-offline:whoami" }), [{ type: "pk-offline:you", user: U1 }]);
  w.net.handler = w.page("anon");
  await w.dispatch("/phoenix_kit/users/log-in", "navigate");
  assert.deepEqual(await w.message({ type: "pk-offline:whoami" }), [{ type: "pk-offline:you", user: null }]);
  w.net.handler = w.page("<script>");
  await w.dispatch("/phoenix_kit/admin", "navigate");
  assert.deepEqual(await w.message({ type: "pk-offline:whoami" }), [{ type: "pk-offline:you", user: null }], "a malformed value is nobody");
});

test("the person survives a worker restart (kept in pk-sw-state)", async () => {
  const caches = cacheStorage();
  const w = boot({ caches });
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  await new Promise((r) => setTimeout(r, 5));
  const again = boot({ caches });
  assert.deepEqual(await again.message({ type: "pk-offline:whoami" }), [{ type: "pk-offline:you", user: U1 }]);
});

test("a host page outside the kit's prefix goes to the network as it is, once", async () => {
  const w = boot();
  const r = await w.dispatch("/shop/cart", "navigate");
  assert.equal(r.ours, true, "answered here, so Etcher's listener cannot answer its copy");
  assert.equal(r.count, 1);
  assert.equal(await r.response.text(), "net:" + ORIGIN + "/shop/cart");
  const other = await w.dispatch("https://elsewhere.example/page", "navigate");
  assert.equal(other.ours, false, "another origin's page is not this worker's");
});

// Codex, 3.13.0 verification: with the kit under a prefix, Etcher's
// listener answered its copy of a HOST page to whoever was signed in, a
// copy stamped with another account or with no stamp at all.
test("Etcher's copy of a host page outside the prefix: only for its own account", async () => {
  const w = boot();
  const e = await w.caches.open("etcher-offline-v1");
  const html = "<html><head></head><body>A's board</body></html>";
  await e.put(ORIGIN + "/host/board", new Response(html, { headers: { "content-type": "text/html", "x-pk-user": U1 } }));
  await e.put(ORIGIN + "/host/unstamped", new Response(html, { headers: { "content-type": "text/html" } }));
  // Etcher's index says it keeps both, so its own listener would answer them.
  await e.put(ORIGIN + "/__etcher_offline_index__", new Response(JSON.stringify({ urls: [ORIGIN + "/host/board", ORIGIN + "/host/unstamped"], prefixes: [] })));

  w.net.handler = w.page(U2);
  await w.dispatch("/phoenix_kit/home", "navigate");
  w.net.online = false;
  await assert.rejects(w.dispatch("/host/board", "navigate"), /Failed to fetch/, "A's copy is not B's");
  await assert.rejects(w.dispatch("/host/unstamped", "navigate"), /Failed to fetch/, "a copy that names nobody neither");

  w.net.online = true;
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/home", "navigate");
  w.net.online = false;
  const own = await w.dispatch("/host/board", "navigate");
  assert.match(await own.response.text(), /A's board/, "A gets A's copy back");
  await assert.rejects(w.dispatch("/host/unstamped", "navigate"), /Failed to fetch/);
});

test("keeping a page: only the person's own, then answered offline with any query", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin/media", "navigate");
  w.net.handler = (url) => /\.js$/.test(url) ? new Response("js", { headers: { "content-type": "text/javascript" } }) : w.page(U1)(url);
  const [reply] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media?file=abc", urls: [ORIGIN + "/assets/app.js", "https://cdn.example/x.js"] });
  assert.equal(reply.type, "pk-offline:shell-kept");
  assert.equal(reply.kept, 3, "the page, its script and the one of the asset origin");
  assert.ok(w.caches.all.has("pk-shell:" + U1));

  w.net.online = false;
  const nav = await w.dispatch("/phoenix_kit/admin/media?file=other", "navigate");
  assert.equal(nav.answered, true);
  const html = await nav.response.text();
  assert.match(html, /<meta name="pk-offline-copy" content="1">/);
  const js = await w.dispatch("/assets/app.js");
  assert.equal(await js.response.text(), "js", "its script too");
});

test("the server's answer decides whose copy a kept page is (another account signed in meanwhile)", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  w.net.handler = w.page(U2);
  const [reply] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [] });
  assert.equal(reply.kept, 1);
  assert.equal(w.caches.all.has("pk-shell:" + U1), false, "never under the one who left");
  assert.ok(w.caches.all.has("pk-shell:" + U2));
});

test("signed out: nothing kept, nothing answered from copies", async () => {
  const w = boot();
  const [reply] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [] });
  assert.equal(reply.reason, "signed_out");
  const e = await w.caches.open("etcher-offline-v1");
  await e.put(ORIGIN + "/phoenix_kit/admin/media", new Response("<html><head></head></html>"));
  w.net.online = false;
  await assert.rejects(w.dispatch("/phoenix_kit/admin/media", "navigate"), /Failed to fetch/, "not even Etcher's copy");
});

test("another person's kept page is never answered", async () => {
  const caches = cacheStorage();
  const shell = await caches.open("pk-shell:" + U2);
  await shell.put(ORIGIN + "/phoenix_kit/admin/media", new Response("<html><head></head>U2</html>"));
  const w = boot({ caches });
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  w.net.online = false;
  await assert.rejects(w.dispatch("/phoenix_kit/admin/media", "navigate"));
});

test("offline, a page Etcher kept is the fallback, marked Etcher's way", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  const e = await w.caches.open("etcher-offline-v1");
  await e.put(ORIGIN + "/phoenix_kit/admin/media?file=1", new Response("<html><head></head>kept</html>", { headers: { "x-pk-user": U1 } }));
  w.net.online = false;
  const nav = await w.dispatch("/phoenix_kit/admin/media?file=1", "navigate");
  assert.match(await nav.response.text(), /etcher-offline-copy/);
  assert.equal(nav.count, 1, "Etcher's listener left it alone");
});

// ── Etcher's copies are one cache for the whole browser ─────────────────────

async function etcherKeeps(w, url, who) {
  const e = await w.caches.open("etcher-offline-v1");
  await e.put(ORIGIN + url, new Response("<html><head></head>kept for " + who + "</html>", {
    headers: { "content-type": "text/html", "x-pk-user": who },
  }));
}

test("Etcher's copy of a page is answered only for the account it was kept for", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  await etcherKeeps(w, "/phoenix_kit/admin/media?file=1", U1);
  // Another account signs in on this browser (switching accounts is no logout).
  w.net.handler = w.page(U2);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  w.net.online = false;
  await assert.rejects(w.dispatch("/phoenix_kit/admin/media?file=1", "navigate").then((r) => r.response));
  // Back to the first account: its copy again.
  w.net.online = true;
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  w.net.online = false;
  const nav = await w.dispatch("/phoenix_kit/admin/media?file=1", "navigate");
  assert.match(await nav.response.text(), /kept for 019a0000-0000-7000-8000-000000000001/);
});

test("a page Etcher kept that names nobody is not answered (kept before pages carried x-pk-user)", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  const e = await w.caches.open("etcher-offline-v1");
  await e.put(ORIGIN + "/phoenix_kit/admin/media?file=1", new Response("<html><head></head>old</html>"));
  await e.put(ORIGIN + "/phoenix_kit/assets/app.js", new Response("js"));
  w.net.online = false;
  await assert.rejects(w.dispatch("/phoenix_kit/admin/media?file=1", "navigate").then((r) => r.response));
  // A file that names nobody (a script, a tile) is still Etcher's to answer.
  const js = await w.dispatch("/phoenix_kit/assets/app.js");
  assert.equal(await js.response.text(), "js");
});

test("first registration: Etcher keeps a page, and the first reload offline opens it", async () => {
  // The page was loaded before the worker controlled it, so no navigation
  // ever told the worker who is signed in; Etcher's keep is the first it hears.
  const w = boot();
  w.net.handler = w.page(U1);
  await w.message({ type: "etcher-offline:keep", page: ORIGIN + "/phoenix_kit/admin/media?file=1", urls: [] });
  assert.deepEqual(await w.message({ type: "pk-offline:whoami" }), [{ type: "pk-offline:you", user: U1 }]);
  w.net.online = false;
  const nav = await w.dispatch("/phoenix_kit/admin/media?file=1", "navigate");
  assert.match(await nav.response.text(), /etcher-offline-copy/);
});

test("Etcher's keep does not read the page again once the person is known", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  w.net.calls.length = 0;
  await w.message({ type: "etcher-offline:keep", page: ORIGIN + "/phoenix_kit/admin/media?file=1", urls: [] });
  assert.equal(w.net.calls.filter((u) => u.endsWith("/media?file=1")).length, 1, "only Etcher's own fetch");
});

// ── waiting for the network ─────────────────────────────────────────────────

test("a slow page nothing kept is waited for, not cut at the network wait", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  w.net.handler = (url) => new Promise((resolve) => setTimeout(() => resolve(w.page(U1)(url)), 6200));
  const nav = await w.dispatch("/phoenix_kit/admin/reports", "navigate");
  assert.match(await nav.response.text(), /reports/);
});

test("a slow page that is kept: the kept copy after the network wait", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [] });
  w.net.handler = (url) => new Promise((resolve) => setTimeout(() => resolve(w.page(U1)(url)), 6500));
  const nav = await w.dispatch("/phoenix_kit/admin/media", "navigate");
  assert.match(await nav.response.text(), /pk-offline-copy/);
});

// ── a download takes the version it asked for, or nothing ───────────────────

// Codex, 3.13.0 verification: the kit's assets on another origin
// (PHOENIX_KIT_LIB_BASE) were dropped before counting, so a folder was
// "ready" with no admin bundle to start the page offline.
test("the kit's assets on another origin are kept, counted and answered offline", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin/media", "navigate");
  const modes = [];
  w.net.handler = (url, req) => {
    if (/cdn\.example/.test(url)) {
      modes.push(req.mode);
      return new Response("cdn:" + url, { headers: { "content-type": "text/javascript", "access-control-allow-origin": "*" } });
    }
    return w.page(U1)(url);
  };
  const admin = "https://cdn.example/lib/phoenix_kit_admin-1.js";
  const [reply] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [admin] });
  assert.deepEqual([reply.kept, reply.failed], [2, 0]);
  assert.deepEqual(modes, ["cors"], "asked for with CORS, so the answer is checked");

  w.net.online = false;
  const fresh = boot({ caches: w.caches });
  fresh.net.online = false;
  const js = await fresh.dispatch(admin, "no-cors", "script");
  assert.equal(js.answered, true, "answered on a cold start too, before the index is read");
  assert.equal(await js.response.text(), "cdn:" + admin);
  fresh.net.online = true;
  const other = await fresh.dispatch("https://ads.example/x.png", "no-cors", "image");
  assert.equal(other.ours, false, "another origin's picture is not ours");
});

test("an asset of another origin that does not come is a failure; an optional one is not counted", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin/media", "navigate");
  w.net.handler = (url) => {
    if (/cdn\.example|ads\.example/.test(url)) throw new TypeError("Failed to fetch");
    return w.page(U1)(url);
  };
  const [reply] = await w.message({
    type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media",
    urls: ["https://cdn.example/lib/tessera-1.js"], optional: ["https://ads.example/tag.js"]
  });
  assert.deepEqual([reply.kept, reply.failed], [0, 1], "the CDN library failed, so nothing is kept; the ad not counted");
});

test("an asset origin with no CORS headers: kept as the page's own script gets it (opaque)", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin/media", "navigate");
  const modes = [];
  w.net.handler = (url, req) => {
    if (/cdn\.example/.test(url)) {
      modes.push(req.mode);
      if (req.mode === "cors") throw new TypeError("CORS");
      const r = new Response("cdn", {});
      Object.defineProperty(r, "type", { value: "opaque" });
      return r;
    }
    return w.page(U1)(url);
  };
  const [reply] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: ["https://cdn.example/lib/etcher-1.js"] });
  assert.deepEqual([reply.kept, reply.failed, reply.unverified], [0, 0, 1], "unchecked (it may be an error page), so nothing is kept");
  assert.deepEqual(modes, ["cors", "no-cors"]);
});

// Codex, 3.13.0 verification: folder A's download kept the admin bundle;
// folder B's, in another tab, got a 404 with no CORS headers for the same
// address and wrote that opaque answer over it. A was still "ready" and
// opened offline without its controls. A keep writes all of it or nothing.
test("a failed keep leaves the copies an earlier keep made as they were", async () => {
  const caches = cacheStorage();
  const w = boot({ caches });
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin/media", "navigate");
  const admin = "https://cdn.example/lib/phoenix_kit_admin-1.js";
  let cdn = "ok";
  w.net.handler = (url, req) => {
    if (/cdn\.example/.test(url)) {
      if (cdn === "ok") return new Response("admin bundle", { headers: { "content-type": "text/javascript" } });
      if (req.mode === "cors") throw new TypeError("CORS");
      const r = new Response("Not Found", {});
      Object.defineProperty(r, "type", { value: "opaque" });
      return r;
    }
    return new Response("<html><head></head><body>" + (cdn === "ok" ? "folder A" : "folder B") + "</body></html>",
      { headers: { "content-type": "text/html", "x-pk-user": U1 } });
  };
  const [a] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media?folder=A", urls: [admin] });
  assert.deepEqual([a.kept, a.failed, a.unverified], [2, 0, 0]);

  cdn = "404";
  const [b] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media?folder=B", urls: [admin], optional: [] });
  assert.deepEqual([b.kept, b.unverified], [0, 1]);
  cdn = "down";
  w.net.handler = (url) => { if (/cdn\.example/.test(url)) throw new TypeError("Failed to fetch"); return w.page(U1)(url); };
  const [c] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media?folder=C", urls: [admin] });
  assert.deepEqual([c.kept, c.failed], [0, 1]);

  const fresh = boot({ caches });
  fresh.net.online = false;
  const js = await fresh.dispatch(admin, "no-cors", "script");
  assert.equal(await js.response.text(), "admin bundle", "A's admin bundle, not B's 404");
  const nav = await fresh.dispatch("/phoenix_kit/admin/media?folder=A", "navigate");
  assert.match(await nav.response.text(), /folder A/, "and A's page, not B's or C's");
});

const media = ORIGIN + "/phoenix_kit/admin/media";
const shell = (urls, opts) => ({ type: "pk-offline:shell", page: media, urls, ...opts });
const htmlPage = (body) => new Response("<html><head></head>" + body + "</html>", {
  headers: { "content-type": "text/html", "x-pk-user": U1 }
});

for (const fault of ["body interrupted", "Vary: *", "pointer write rejected"]) {
  test("a failed shell write preserves the active page and all its assets after restart: " + fault, async () => {
    const w = boot();
    const shared = ORIGIN + "/app.js", admin = ORIGIN + "/admin-v2.js";
    w.net.handler = (url) => url === media ? htmlPage("folder A") : new Response("app A");
    assert.equal((await w.message(shell([shared])))[0].kept, 2);
    w.net.handler = (url) => {
      if (url === media) return htmlPage("folder B");
      if (url === shared) return new Response("app B");
      if (fault === "Vary: *") return new Response("admin", { headers: { vary: "*" } });
      if (fault === "body interrupted") return new Response(new ReadableStream({
        start(c) { c.enqueue(new Uint8Array([1])); },
        pull(c) { c.error(new Error("connection lost after headers")); }
      }));
      return new Response("admin");
    };
    if (fault === "pointer write rejected") {
      const state = await w.caches.open("pk-sw-state");
      const put = state.put;
      state.put = async (key, res) => {
        if (String(key).includes("__pk_shell_slot__")) throw new Error("quota");
        return put(key, res);
      };
    }
    const [reply] = await w.message(shell([shared, admin]));
    assert.equal(reply.kept, 0);
    assert.ok(reply.failed > 0);
    const cold = boot({ caches: w.caches });
    cold.net.online = false;
    assert.match(await (await cold.dispatch(media, "navigate")).response.text(), /folder A/);
    assert.equal(await (await cold.dispatch(shared)).response.text(), "app A");
    await assert.rejects(cold.dispatch(admin), /Failed to fetch/);
  });
}

test("overlapping keeps preserve other paths and assets across slot reuse and restart", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  const pages = [media, media + "/other", media + "/last"];
  const saves = await Promise.all(pages.map(page => w.message(shell([page + ".js"], { page }))));
  for (const [reply] of saves) assert.equal(reply.kept, 2);
  const cold = boot({ caches: w.caches });
  cold.net.online = false;
  for (const page of pages) {
    assert.ok((await (await cold.dispatch(page, "navigate")).response.text()).includes(page));
    assert.ok((await (await cold.dispatch(page + ".js")).response.text()).includes(page + ".js"));
  }
});

test("a build mismatch in either direction stops before parsing or fetching files", async () => {
  const w = boot();
  for (const [tab, server] of [["a", "b"], ["a", null], [null, "b"]]) {
    w.net.handler = () => {
      const res = htmlPage("next");
      if (server) res.headers.set("x-pk-build", server);
      return res;
    };
    const [reply] = await w.message(shell([ORIGIN + "/app.js"], { build: tab }));
    assert.deepEqual([reply.reason, reply.kept, reply.failed], ["reload", 0, 1]);
  }
  assert.deepEqual(w.net.calls, [media, media, media]);
  assert.equal(w.checks.length, 0);
});

test("a matching build still checks the URLs of the page", async () => {
  const w = boot();
  w.net.handler = () => {
    const res = htmlPage('<script src="/new.js"></script>');
    res.headers.set("x-pk-build", "a");
    return res;
  };
  const [reply] = await w.message(shell([], { build: "a" }));
  assert.equal(reply.reason, "reload");
  assert.equal(w.checks.length, 1);
});

test("a fresh page referencing a new install digest requires a reload before replacing the old page", async () => {
  const w = boot();
  const facts = (v) => "https://cdn.example/phoenix_kit_modules-" + v.repeat(32) + ".js?vsn=d&x=1";
  let version = "1";
  w.net.handler = (url) => url === media
    ? htmlPage('<!-- <script src="/ignore.js"></script> --><script type="module" src="' +
        facts(version).replace("&", "&amp;") + '"></script>')
    : new Response("facts " + version);
  assert.equal((await w.message(shell([facts("1")])))[0].kept, 2);
  version = "2";
  const [stale] = await w.message(shell([facts("1")], { requestId: 7 }));
  assert.deepEqual([stale.kept, stale.reason, stale.requestId], [0, "reload", 7]);
  w.net.online = false;
  assert.match(await (await w.dispatch(media, "navigate")).response.text(), /modules-1111/);
  w.net.online = true;
  assert.equal((await w.message(shell([facts("2")])))[0].kept, 2);
  const cold = boot({ caches: w.caches });
  cold.net.online = false;
  assert.match(await (await cold.dispatch(media, "navigate")).response.text(), /modules-2222/);
  assert.equal(await (await cold.dispatch(facts("2"), "cors", "script")).response.text(), "facts 2");
});

// The worker has no HTML parser: the tab that asked reads the page with the
// browser's (DOMParser) and answers with the files it names.
test("the tab that asked reads exactly the page the worker keeps", async () => {
  const w = boot();
  w.net.handler = (url) => url === media ? htmlPage('<script src="/app.js"></script>fresh body') : new Response("x");
  const [r] = await w.message(shell([ORIGIN + "/app.js"]));
  assert.equal(r.kept, 2);
  assert.equal(w.checks.length, 1);
  assert.equal(w.checks[0].url, media);
  assert.match(w.checks[0].html, /fresh body/);
  w.net.online = false;
  const kept = await (await w.dispatch(media, "navigate")).response.text();
  assert.match(kept, /fresh body/, "the page kept is the page the tab read");
});

const served = (url) => url === media ? htmlPage('<script src="/app.js"></script>') : new Response("app");

for (const [name, answer, opts] of [
  ["a file of the site's origin", { files: [ORIGIN + "/new.js"] }],
  ["a file marked data-pk-offline-required", { files: ["https://ads.example/x.js"], marked: ["https://ads.example/x.js"] }],
  ["a kit file by name on another origin", { files: ["https://js.example/phoenix_kit_modules-" + "a".repeat(32) + ".js"] }],
  ["a file on the kit's origin", { files: ["https://cdn.example/lib/other.js"] }, { kitOrigins: ["https://cdn.example"] }],
  ["inline install facts naming another library", { inline: ['window.PHOENIX_KIT_LIBS={admin:{file:"admin-new.js"}};'] }, { files: { admin: "admin-old.js" } }],
]) {
  test("the fresh page names " + name + " the tab does not have: refused, nothing kept", async () => {
    const w = boot();
    w.net.handler = served;
    w.tab = () => Object.assign({ files: [], marked: [], inline: [] }, answer);
    const [r] = await w.message(shell([ORIGIN + "/app.js"], opts));
    assert.deepEqual([r.kept, r.reason], [0, "reload"]);
    assert.deepEqual((await w.caches.keys()).filter((k) => k.startsWith("pk-shell:")), [], "nothing kept");
  });
}

test("a file of another origin the tab does not have is not needed", async () => {
  const w = boot();
  w.net.handler = served;
  w.tab = () => ({ files: ["https://ads.example/x.js"], marked: [], inline: ['window.PHOENIX_KIT_LIBS={admin:{file:"admin-1.js"}};'] });
  const [r] = await w.message(shell([ORIGIN + "/app.js"], { files: { admin: "admin-1.js" } }));
  assert.deepEqual([r.kept, r.reason], [2, null]);
});

for (const [name, tab] of [
  ["no answer (a tab on an older bundle, a closed tab)", () => null],
  ["an answer without its lists (the page could not be read)", () => ({ files: [] })],
]) {
  test(name + " is a refusal, and nothing is kept", async () => {
    const w = boot({ fastChecks: true });
    w.net.handler = served;
    w.tab = tab;
    const [r] = await w.message(shell([ORIGIN + "/app.js"]));
    assert.deepEqual([r.kept, r.reason], [0, "reload"]);
    assert.deepEqual((await w.caches.keys()).filter((k) => k.startsWith("pk-shell:")), [], "nothing kept");
  });
}

test("an answer from another tab is not taken", async () => {
  const w = boot({ fastChecks: true });
  w.net.handler = served;
  w.tab = (m) => {
    const other = { id: "tab-2", postMessage() {} };
    w.listeners.message.forEach((fn) => fn({ data: { type: "pk-offline:checked", check: m.check, files: [], marked: [], inline: [] }, source: other, waitUntil() {} }));
    return null;
  };
  const [r] = await w.message(shell([ORIGIN + "/app.js"]));
  assert.deepEqual([r.kept, r.reason], [0, "reload"]);
});

test("a background refresh cannot replace a required script shared with another page", async () => {
  const w = boot();
  const url = "https://cdn.example/shared.js";
  let body = "required", requests = 0;
  w.net.handler = (src, req) => {
    if (src !== url) return w.page(U1)(src);
    requests++;
    assert.equal(req.headers.has("x-pk-optional"), false);
    return new Response(body);
  };
  const optional = shell([], { page: media + "/secondary", optional: [url] });
  const offline = async () => {
    const cold = boot({ caches: w.caches });
    cold.net.online = false;
    return (await cold.dispatch(url, "no-cors", "script")).response.text();
  };
  await w.message(shell([url]));
  body = "<html>sign in</html>";
  await w.message(optional);
  assert.equal(await offline(), "required");
  assert.equal(requests, 1);
});

test("a checked optional script can be refreshed until a page requires it", async () => {
  const w = boot();
  const url = "https://cdn.example/widget.js";
  let version = "first";
  const sent = [];
  w.net.handler = (src, req) => {
    if (src !== url) return w.page(U1)(src);
    sent.push(req.headers.has("x-pk-optional"));
    return new Response(version);
  };
  const optional = shell([], { optional: [url] });
  await w.message(optional);
  await w.message(shell([], { page: media + "/other" }));
  version = "second";
  await w.message(optional);
  w.net.online = false;
  assert.equal(await (await w.dispatch(url, "no-cors", "script")).response.text(), "second");
  w.net.online = true;
  version = "pinned";
  await w.message(shell([url], { page: media + "/other" }));
  version = "unexpected";
  await w.message(optional);
  w.net.online = false;
  assert.equal(await (await w.dispatch(url, "no-cors", "script")).response.text(), "pinned");
  assert.deepEqual(sent, [false, false, false], "the cache marker stays on the device");
});

test("changed library names also require reloading inline or undigested install facts", async () => {
  const w = boot();
  const src = ORIGIN + "/phoenix_kit_modules.js";
  const facts = 'window.PHOENIX_KIT_LIBS={admin:{file:"admin-new.js"}};';
  for (const inline of [false, true]) {
    w.net.handler = (url) => url === media
      ? htmlPage(inline ? "<script>" + facts + "</script>" : '<script src="' + src + '"></script>')
      : new Response(url === src ? facts : "admin");
    const save = (admin) => w.message(shell([ORIGIN + "/" + admin, ...(inline ? [] : [src])], { files: { admin } }));
    assert.equal((await save("admin-old.js"))[0].reason, "reload");
    assert.equal((await save("admin-new.js"))[0].failed, 0);
  }
});

test("a slow optional script starts after readiness and cannot delay offline use", async () => {
  const w = boot();
  const tag = "https://ads.example/tag.js";
  let release, started, reply, lifetime;
  const fetching = new Promise(resolve => { started = resolve; });
  w.net.handler = (url) => url === tag
    ? new Promise(resolve => { release = resolve; started(); })
    : w.page(U1)(url);
  w.listeners.message[0]({
    data: shell([ORIGIN + "/app.js"], { optional: [tag] }),
    source: w.tabSource((r) => { reply = r; }),
    waitUntil(p) { lifetime = p; }
  });
  await fetching;
  try {
    assert.equal(reply?.kept, 2);
    w.net.online = false;
    assert.match(await (await w.dispatch(media, "navigate")).response.text(), /pk-offline-copy/);
  } finally {
    release(new Response("analytics"));
    await lifetime;
  }
  assert.equal(await (await w.dispatch(tag, "no-cors", "script")).response.text(), "analytics");
});

test("an optional file that cannot be checked never replaces one that could", async () => {
  const caches = cacheStorage();
  const w = boot({ caches });
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin/media", "navigate");
  const tag = "https://ads.example/tag.js";
  let good = true;
  w.net.handler = (url, req) => {
    if (/ads\.example/.test(url)) {
      if (good) return new Response("tag", {});
      if (req.mode === "cors") throw new TypeError("CORS");
      const r = new Response("oops", {});
      Object.defineProperty(r, "type", { value: "opaque" });
      return r;
    }
    return w.page(U1)(url);
  };
  await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [], optional: [tag] });
  good = false;
  await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [], optional: [tag] });
  const cold = boot({ caches });
  cold.net.online = false;
  assert.equal(await (await cold.dispatch(tag, "no-cors", "script")).response.text(), "tag");
});

// 3.13.0 review of cbac041e3: optional files were never fetched again once
// kept, so an unchecked copy (perhaps an error page) stayed for good.
test("a checked optional file replaces an unchecked copy kept before it", async () => {
  const caches = cacheStorage();
  const w = boot({ caches });
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin/media", "navigate");
  const tag = "https://ads.example/tag.js";
  let good = false;
  w.net.handler = (url, req) => {
    if (/ads\.example/.test(url)) {
      if (good) return new Response("tag", {});
      if (req.mode === "cors") throw new TypeError("CORS");
      const r = new Response("oops", {});
      Object.defineProperty(r, "type", { value: "opaque" });
      return r;
    }
    return w.page(U1)(url);
  };
  await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [], optional: [tag] });
  good = true;
  await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [], optional: [tag] });
  const cold = boot({ caches });
  cold.net.online = false;
  assert.equal(await (await cold.dispatch(tag, "no-cors", "script")).response.text(), "tag");
});

// Codex, 3.13.0 verification: a slow answer to a request A made in one tab,
// landing after B signed in another, wrote A back as the person, and A's
// pages opened offline for B. The person is the one of the request that
// STARTED last, whichever answer comes last.
for (const next of [U2, "anon"]) {
  test(`a late answer to an older request does not bring A back (then ${next === "anon" ? "signed out" : "B"})`, async () => {
    const caches = cacheStorage();
    const w = boot({ caches });
    w.net.handler = w.page(U1);
    await w.dispatch("/phoenix_kit/home", "navigate");
    const e = await w.caches.open("etcher-offline-v1");
    const html = "<html><head></head><body>A's board</body></html>";
    await e.put(ORIGIN + "/phoenix_kit/board", new Response(html, { headers: { "content-type": "text/html", "x-pk-user": U1 } }));
    await e.put(ORIGIN + "/host/board", new Response(html, { headers: { "content-type": "text/html", "x-pk-user": U1 } }));

    // Tab 2: a slow page, asked for while A was signed in.
    let release;
    const held = new Promise((r) => { release = r; });
    w.net.handler = (url) => (/\/host\/slow/.test(url) ? held.then(() => w.page(U1)(url)) : w.page(next)(url));
    const slow = w.dispatch("/host/slow", "navigate");
    await new Promise((r) => setTimeout(r, 2));
    // Tab 1: B (or nobody), asked for later and answered first.
    await w.dispatch("/phoenix_kit/home", "navigate");
    release();
    await slow;
    await new Promise((r) => setTimeout(r, 5));

    assert.deepEqual(await w.message({ type: "pk-offline:whoami" }), [{ type: "pk-offline:you", user: next === "anon" ? null : next }]);
    // And what a restarted worker reads from pk-sw-state.
    const fresh = boot({ caches });
    fresh.net.online = false;
    assert.deepEqual(await fresh.message({ type: "pk-offline:whoami" }), [{ type: "pk-offline:you", user: next === "anon" ? null : next }]);
    await assert.rejects(fresh.dispatch("/phoenix_kit/board", "navigate"), /Failed to fetch/);
    await assert.rejects(fresh.dispatch("/host/board", "navigate"), /Failed to fetch/);
  });
}

test("a late answer that names the same person still counts as learning them", async () => {
  const w = boot();
  let release;
  const held = new Promise((r) => { release = r; });
  w.net.handler = (url) => held.then(() => w.page(U1)(url));
  const slow = w.dispatch("/phoenix_kit/home", "navigate");
  release();
  await slow;
  assert.deepEqual(await w.message({ type: "pk-offline:whoami" }), [{ type: "pk-offline:you", user: U1 }]);
});

test("a download of a newer version never gets the older bytes the pack holds", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  await packFile(w.caches, U1, "small", "A");
  await w.message({ type: "pk-offline:packs-changed" });
  w.net.online = false;
  const url = ORIGIN + "/phoenix_kit/file/" + FILE + "/small/tok?v=B";
  // Shown on the page: the older copy is better than nothing.
  const shown = await w.dispatch(url);
  assert.equal(await shown.response.text(), "bytes:small:A");
  // Downloaded: refused, so the downloader does not store A as B.
  const req = new Request(url + "&pk_download=1");
  let responded = null;
  const event = { request: req, respondWith(p) { responded = p; }, waitUntil() {} };
  Object.defineProperty(req, "mode", { value: "cors" });
  for (const fn of w.listeners.fetch) fn.call(w.self, event);
  await assert.rejects(responded);
});

test("a downloaded file is answered whatever its token, at once when its version matches", async () => {
  const caches = cacheStorage();
  await packFile(caches, U1, "large", "abc");
  const w = boot({ caches });
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  await w.message({ type: "pk-offline:packs-changed" });
  w.net.handler = null;
  w.net.calls.length = 0;

  const r = await w.dispatch(`/phoenix_kit/file/${FILE}/large/w1abc-SIGNED?v=abc`);
  assert.equal(await r.response.text(), "bytes:large:abc");
  assert.equal(w.net.calls.filter((u) => /\/file\//.test(u)).length, 0, "no network");
  assert.equal(r.count, 1);

  const stale = await w.dispatch(`/phoenix_kit/file/${FILE}/large/other-token?v=NEW`);
  assert.match(await stale.response.text(), /^net:/, "a newer version: the network first");
  w.net.online = false;
  const off = await w.dispatch(`/phoenix_kit/file/${FILE}/large/expired-token?v=NEW`);
  assert.equal(await off.response.text(), "bytes:large:abc", "offline: the copy we have");
});

test("a file no download holds goes on to Etcher's listener", async () => {
  const caches = cacheStorage();
  await packFile(caches, U1, "large", "abc");
  const w = boot({ caches });
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  await w.message({ type: "pk-offline:packs-changed" });
  w.net.handler = null;
  const r = await w.dispatch(`/phoenix_kit/file/${FILE}/small/t?v=abc`);
  assert.equal(r.ours, false, "not ours");
  assert.equal(r.count, 1, "Etcher's listener answered it, once");
});

test("another person's download is not answered", async () => {
  const caches = cacheStorage();
  await packFile(caches, U2, "large", "abc");
  const w = boot({ caches });
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  await w.message({ type: "pk-offline:packs-changed" });
  w.net.online = false;
  let text = null;
  try { const r = await w.dispatch(`/phoenix_kit/file/${FILE}/large/t?v=abc`); text = r.response && (await r.response.text()); } catch (_) {}
  assert.notEqual(text, "bytes:large:abc");
});

test("cold start offline (the worker just woke): a downloaded file is answered", async () => {
  const caches = cacheStorage();
  await packFile(caches, U1, "large", "abc");
  const state = await caches.open("pk-sw-state");
  await state.put(ORIGIN + "/__pk_sw_state__", new Response(JSON.stringify({ user: U1 })));
  const w = boot({ caches });
  w.net.online = false;
  const r = await w.dispatch(`/phoenix_kit/file/${FILE}/large/t?v=abc`);
  assert.equal(r.answered, true);
  assert.equal(await r.response.text(), "bytes:large:abc");
  assert.equal(r.count, 1, "Etcher's listener left it alone");
});

test("every cache core's part writes is named pk-… (the logout wipes them)", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin", urls: [ORIGIN + "/a.js"] });
  for (const name of w.caches.all.keys()) assert.match(name, /^pk-/);
});

test("cold start offline: a kept page's script is answered before the index is read", async () => {
  const caches = cacheStorage();
  const state = await caches.open("pk-sw-state");
  await state.put(ORIGIN + "/__pk_sw_state__", new Response(JSON.stringify({ user: U1 })));
  const shell = await caches.open("pk-shell:" + U1);
  await shell.put(ORIGIN + "/assets/app.js", new Response("kept js"));
  const w = boot({ caches });
  w.net.online = false;
  const r = await w.dispatch("/assets/app.js");
  assert.equal(r.ours, true);
  assert.equal(await r.response.text(), "kept js");
});

test("a kept script, once the index is read, is answered offline; an unkept one is Etcher's", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  w.net.handler = (url) => new Response("v1:" + url);
  await w.message({ type: "pk-offline:shell", page: null, urls: [ORIGIN + "/assets/app.js"] });
  const other = await w.dispatch("/assets/other.js");
  assert.equal(other.ours, false);
  w.net.online = false;
  const r = await w.dispatch("/assets/app.js");
  assert.equal(r.ours, true);
  assert.match(await r.response.text(), /^v1:/);
});

test("before the index is read, a request nothing holds is not cut at the network wait", async () => {
  const w = boot();
  let release;
  w.net.handler = () => new Promise((resolve) => { release = () => resolve(new Response("late")); });
  const pending = w.dispatch("/live/longpoll?vsn=2.0.0");
  // Past NETWORK_WAIT_MS (6 s) a cut request would have failed by now.
  await new Promise((r) => setTimeout(r, 6200));
  release();
  const r = await pending;
  assert.equal(r.ours, true);
  assert.equal(await r.response.text(), "late");
});

test("other origins are never core's, not even before the index is read", async () => {
  const w = boot();
  const r = await w.dispatch("https://cdn.example/lib.js");
  assert.equal(r.ours, false);
});

test("offline, the page kept for a path wins over Etcher's copy of the URL", async () => {
  // Etcher keeps the page a viewer was open on; that copy can be days older
  // than the folder's last download, and the kept page shows `?file=…` itself.
  const w = boot();
  w.net.handler = w.page(U1);
  await w.dispatch("/phoenix_kit/admin", "navigate");
  await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [] });
  const e = await w.caches.open("etcher-offline-v1");
  await e.put(ORIGIN + "/phoenix_kit/admin/media?file=7", new Response("<html><head></head>old viewer 7</html>"));
  w.net.online = false;
  const viewer = await w.dispatch("/phoenix_kit/admin/media?file=7", "navigate");
  const html = await viewer.response.text();
  assert.doesNotMatch(html, /old viewer 7/);
  assert.match(html, /pk-offline-copy/);
  const grid = await w.dispatch("/phoenix_kit/admin/media", "navigate");
  assert.match(await grid.response.text(), /pk-offline-copy/);
});

test("a worker that has seen no page yet learns the person from the page it is asked to keep", async () => {
  const w = boot();
  w.net.handler = w.page(U1);
  const [reply] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [] });
  assert.equal(reply.kept, 1);
  assert.deepEqual(await w.message({ type: "pk-offline:whoami" }), [{ type: "pk-offline:you", user: U1 }]);
  w.net.handler = w.page("anon");
  const [again] = await w.message({ type: "pk-offline:shell", page: ORIGIN + "/phoenix_kit/admin/media", urls: [] });
  assert.equal(again.reason, "signed_out", "a signed-out answer forgets them");
});

"use strict";

// Offline packs (priv/static/assets/phoenix_kit.js: PhoenixKitOffline.packs):
// a set of files downloaded into "pk-pack:<person>:<id>" a few at a time,
// what is already there in the same version skipped, what the manifest no
// longer lists removed, the device's free space checked first, a section of
// the manifest handed to the code registered for it.
//
// Run: mix test.js

const test = require("node:test");
const assert = require("node:assert/strict");
const { createDom } = require("./support/mini_dom.cjs");

const noop = () => {};
const storage = { getItem: () => null, setItem: noop, removeItem: noop, key: () => null, length: 0 };
const boot = createDom();
Object.assign(boot.window, { PhoenixKitHooks: {}, localStorage: storage, sessionStorage: storage, setTimeout, clearTimeout,
  location: { href: "http://localhost/admin", pathname: "/admin", origin: "http://localhost", reload: noop },
  navigator: { userAgent: "node" }, document: boot.document, URL,
  matchMedia: () => ({ matches: false, addEventListener: noop, removeEventListener: noop }) });
boot.document.readyState = "complete";
global.window = boot.window;
global.document = boot.document;
global.localStorage = storage;
Object.defineProperty(global, "navigator", { value: boot.window.navigator, configurable: true });
global.CustomEvent = boot.CustomEvent;
const { offline } = require("../../priv/static/assets/phoenix_kit.js");

const ORIGIN = "http://localhost";

function cacheStorage() {
  const all = new Map();
  const keyOf = (r) => (typeof r === "string" ? new URL(r, ORIGIN).href : r.url);
  return {
    all,
    open: async (n) => {
      if (!all.has(n)) {
        const m = new Map();
        all.set(n, {
          m,
          put: async (r, res) => { m.set(keyOf(r), res); },
          match: async (r) => (m.has(keyOf(r)) ? m.get(keyOf(r)).clone() : undefined),
          keys: async () => Array.from(m.keys(), (u) => new Request(u)),
          delete: async (r) => m.delete(keyOf(r)),
        });
      }
      return all.get(n);
    },
    keys: async () => Array.from(all.keys()),
    delete: async (n) => all.delete(n),
  };
}

function page(opts) {
  opts = opts || {};
  const p = createDom();
  const caches = opts.caches || cacheStorage();
  const fetched = [], headers = [];
  let active = 0, peak = 0;
  const win = Object.assign(p.window, {
    document: p.document, setTimeout, clearTimeout, URL, Response, localStorage: storage,
    location: { href: ORIGIN + "/phoenix_kit/admin/media", origin: ORIGIN },
    navigator: { storage: opts.free === undefined ? undefined : { estimate: async () => ({ quota: opts.free, usage: 0 }), persist: async () => true } },
    caches,
    fetch: async (url, init) => {
      fetched.push(url);
      headers.push((init && init.headers) || {});
      active++; peak = Math.max(peak, active);
      await new Promise((r) => setTimeout(r, 2));
      active--;
      if (opts.fail && opts.fail(url)) return new Response("no", { status: opts.status || 500 });
      if (opts.answer) { const a = opts.answer(url); if (a) return a; }
      return new Response("bytes:" + url, { status: 200, headers: { "content-type": "image/jpeg" } });
    },
  });
  p.document.readyState = "complete";
  if (opts.marker !== false) p.body.appendChild(p.el("div", { "data-pk-offline": "", "data-pk-offline-user": "u1" }));
  const api = offline.create(win, { backend: null });
  return { api, caches, fetched, headers, peak: () => peak };
}

const F = (uuid, variant, v, bytes) => ({ uuid, variant, v, bytes: bytes || 10, url: `/phoenix_kit/file/${uuid}/${variant}/tok?v=${v}` });
const U = "019b0000-0000-7000-8000-00000000000";
const manifest = (files, extra) => Object.assign({ id: "media-folder:x", label: "Basement", kind: "media_folder", files }, extra || {});

test("downloads every file into the person's pack, keyed by file and size, with its version", async () => {
  const w = page();
  const r = await w.api.packs.download(manifest([F(U + "1", "small", "a"), F(U + "1", "large", "a"), F(U + "2", "small", "b")]));
  assert.equal(r.ok, true);
  assert.equal(r.fetched, 3);
  const c = w.caches.all.get("pk-pack:u1:media-folder:x");
  assert.ok(c, "pk-pack:<person>:<id>");
  const hit = await c.match(ORIGIN + "/__pk_file__/" + U + "1/large");
  assert.equal(hit.headers.get("x-pk-v"), "a");
  const [meta] = await w.api.packs.list();
  assert.equal(meta.complete, true);
  assert.equal(meta.label, "Basement");
  assert.equal(meta.files, 3);
  assert.equal(meta.bytes, 30);
});

test("a few at a time", async () => {
  const w = page();
  const files = Array.from({ length: 12 }, (_, i) => F(U + (i % 10), "v" + i, "a"));
  await w.api.packs.download(manifest(files), { pauseMs: 0 });
  assert.ok(w.peak() <= 3, "at most three at once, was " + w.peak());
  assert.ok(w.peak() >= 2);
});

test("again: only what is new or changed is fetched, and what is gone is removed", async () => {
  const caches = cacheStorage();
  const w = page({ caches });
  await w.api.packs.download(manifest([F(U + "1", "small", "a"), F(U + "2", "small", "b")]), { pauseMs: 0 });
  w.fetched.length = 0;
  const r = await w.api.packs.download(manifest([F(U + "1", "small", "a"), F(U + "3", "small", "c"), F(U + "2", "small", "b2")].slice(0, 2)), { pauseMs: 0 });
  assert.equal(r.fetched, 1);
  assert.deepEqual(w.fetched.map((u) => new URL(u, ORIGIN).pathname.split("/")[3]), [U + "3"]);
  const keys = (await caches.all.get("pk-pack:u1:media-folder:x").keys()).map((q) => q.url).filter((u) => u.includes("__pk_file__"));
  assert.deepEqual(keys.sort(), [ORIGIN + "/__pk_file__/" + U + "1/small", ORIGIN + "/__pk_file__/" + U + "3/small"]);
  w.fetched.length = 0;
  await w.api.packs.download(manifest([F(U + "1", "small", "a2")]), { pauseMs: 0 });
  assert.equal(w.fetched.length, 1, "a newer version is fetched again");
});

test("not enough free space: nothing starts", async () => {
  const w = page({ free: 30000000 });
  const r = await w.api.packs.download(manifest([F(U + "1", "large", "a", 20000000)]));
  assert.equal(r.ok, false);
  assert.equal(r.reason, "no_space");
  assert.equal(r.need, 20000000);
  assert.equal(w.fetched.length, 0);
  assert.deepEqual(await w.api.packs.list(), []);
  const ok = await page({ free: 1e10 }).api.packs.download(manifest([F(U + "1", "large", "a", 20000000)]), { pauseMs: 0 });
  assert.equal(ok.ok, true);
});

test("a file that keeps failing: the rest is kept, the pack not complete, and the next run fetches only it", async () => {
  let broken = true;
  const caches = cacheStorage();
  const w = page({ caches, fail: (u) => broken && u.includes(U + "2"), status: 404 });
  const r = await w.api.packs.download(manifest([F(U + "1", "small", "a"), F(U + "2", "small", "b")]), { pauseMs: 0 });
  assert.equal(r.ok, false);
  assert.equal(r.reason, "some_failed");
  assert.equal(r.failed, 1);
  assert.equal(w.fetched.filter((u) => u.includes(U + "2")).length, 1, "a refusal is not retried");
  assert.equal((await w.api.packs.list())[0].complete, false);
  broken = false;
  w.fetched.length = 0;
  const again = await w.api.packs.download(manifest([F(U + "1", "small", "a"), F(U + "2", "small", "b")]), { pauseMs: 0 });
  assert.equal(again.ok, true);
  assert.deepEqual(w.fetched.map((u) => new URL(u, ORIGIN).pathname.split("/")[3]), [U + "2"]);
});

test("a server error is tried again", async () => {
  let n = 0;
  const w = page({ fail: () => ++n < 3, status: 503 });
  const r = await w.api.packs.download(manifest([F(U + "1", "small", "a")]), { pauseMs: 0 });
  assert.equal(r.ok, true);
  assert.equal(w.fetched.length, 3);
});

test("a section is handed to the code registered for it, files never", async () => {
  const w = page();
  const seen = [];
  w.api.packs.handle("etcher", (list, m) => { seen.push([list, m.id]); });
  w.api.packs.handle("files", () => seen.push("files!"));
  await w.api.packs.download(manifest([F(U + "1", "small", "a")], { etcher: [{ key: "file:1", shapes: [] }] }), { pauseMs: 0 });
  assert.deepEqual(seen, [[[{ key: "file:1", shapes: [] }], "media-folder:x"]]);
});

test("remove and cancel", async () => {
  const w = page();
  await w.api.packs.download(manifest([F(U + "1", "small", "a")]), { pauseMs: 0 });
  assert.equal(await w.api.packs.remove("media-folder:x"), true);
  assert.deepEqual(await w.api.packs.list(), []);

  const files = Array.from({ length: 20 }, (_, i) => F(U + (i % 10), "v" + i, "a"));
  const run = w.api.packs.download(manifest(files), { pauseMs: 5 });
  setTimeout(() => w.api.packs.cancel("media-folder:x"), 8);
  const r = await run;
  assert.equal(r.reason, "cancelled");
  assert.ok(w.fetched.length < 21);
});

test("no marker, a bad id: nothing", async () => {
  assert.equal((await page({ marker: false }).api.packs.download(manifest([]))).reason, "unavailable");
  assert.equal((await page().api.packs.download({ id: "../x", files: [] })).reason, "bad_manifest");
  assert.deepEqual(await page({ marker: false }).api.packs.list(), []);
});

test("only this person's packs are listed", async () => {
  const caches = cacheStorage();
  await caches.open("pk-pack:u2:media-folder:y");
  const w = page({ caches });
  await w.api.packs.download(manifest([F(U + "1", "small", "a")]), { pauseMs: 0 });
  assert.deepEqual((await w.api.packs.list()).map((p) => p.id), ["media-folder:x"]);
});

// ── a download takes the version it names, and is complete only when usable ──

test("a download says it is one in its URL (the worker answers it no older copy, the server no redirect)", async () => {
  const w = page();
  await w.api.packs.download(manifest([F(U + "1", "small", "a")]), { pauseMs: 0 });
  const u = new URL(w.fetched[0]);
  assert.equal(u.searchParams.get("pk_download"), "1");
  assert.equal(u.searchParams.get("v"), "a");
  assert.deepEqual(w.headers, [{}], "no header: a redirect to a bucket of another origin needs no preflight");
});

// Codex, 3.13.0 verification: the file route redirects an old version to
// the current one, and the browser follows it; B's bytes were stored as A.
test("an answer redirected to another version is not stored under the manifest's", async () => {
  const caches = cacheStorage();
  const w = page({ caches, answer: (url) => {
    const r = new Response("bytes:B", { status: 200, headers: { "content-type": "image/jpeg" } });
    Object.defineProperty(r, "redirected", { value: true });
    Object.defineProperty(r, "url", { value: ORIGIN + "/phoenix_kit/file/" + U + "1/small/tok2?v=B" });
    return r;
  } });
  const r = await w.api.packs.download(manifest([F(U + "1", "small", "A")]), { pauseMs: 0 });
  assert.deepEqual([r.ok, r.reason], [false, "some_failed"]);
  assert.equal(await caches.all.get("pk-pack:u1:media-folder:x").match(ORIGIN + "/__pk_file__/" + U + "1/small"), undefined);
  assert.equal(w.fetched.length, 1, "told so, not tried again in this run");
});

test("a redirect to the same version (a bucket's object) is stored", async () => {
  const w = page({ answer: () => {
    const r = new Response("bytes:A", { status: 200, headers: { "content-type": "image/jpeg" } });
    Object.defineProperty(r, "redirected", { value: true });
    Object.defineProperty(r, "url", { value: "https://bucket.example/obj/abc.jpg" });
    return r;
  } });
  const r = await w.api.packs.download(manifest([F(U + "1", "small", "A")]), { pauseMs: 0 });
  assert.equal(r.ok, true);
});

// Codex, 3.13.0 verification: the file route's placeholder while an edit
// renders (200, gray SVG) was stored as the photo, under its version, and
// the next run fetched nothing.
for (const status of ["editing", "edit-failed", "pending"]) {
  test(`a stand-in (${status}) is not stored, and the next run fetches the photo at the same version`, async () => {
    const caches = cacheStorage();
    let standIn = true;
    const w = page({ caches, answer: () => standIn
      ? new Response("<svg/>", { status: 200, headers: { "content-type": "image/svg+xml", "x-variant-status": status } })
      : null });
    const m = manifest([F(U + "1", "small", "A")]);
    const r = await w.api.packs.download(m, { pauseMs: 0 });
    assert.deepEqual([r.ok, r.reason], [false, "some_failed"]);
    assert.equal(await caches.all.get("pk-pack:u1:media-folder:x").match(ORIGIN + "/__pk_file__/" + U + "1/small"), undefined);
    standIn = false;
    w.fetched.length = 0;
    const again = await w.api.packs.download(m, { pauseMs: 0 });
    assert.equal(again.ok, true);
    assert.equal(again.fetched, 1);
    const hit = await caches.all.get("pk-pack:u1:media-folder:x").match(ORIGIN + "/__pk_file__/" + U + "1/small");
    assert.match(await hit.text(), /^bytes:/);
  });
}

test("the server's 409 (the version moved on) leaves the pack to finish with a new manifest", async () => {
  const w = page({ fail: () => true, status: 409 });
  const r = await w.api.packs.download(manifest([F(U + "1", "small", "A")]), { pauseMs: 0 });
  assert.deepEqual([r.ok, r.reason], [false, "some_failed"]);
  assert.equal(w.fetched.length, 1);
  assert.equal((await w.api.packs.list())[0].complete, false);
});

test("a refresh answered with the older copy (an older worker, offline): not stored as the new version", async () => {
  const caches = cacheStorage();
  let offline = false;
  // What a worker from before the rule does offline: the pack's copy, with its own version.
  const w = page({ caches, answer: (url) => offline ? new Response("bytes:A", { headers: { "x-pk-v": "A" } }) : null });
  assert.equal((await w.api.packs.download(manifest([F(U + "1", "small", "A")]), { pauseMs: 0 })).ok, true);
  offline = true;
  const r = await w.api.packs.download(manifest([F(U + "1", "small", "B")]), { pauseMs: 0 });
  assert.equal(r.ok, false);
  assert.equal(r.reason, "some_failed");
  const hit = await caches.all.get("pk-pack:u1:media-folder:x").match(ORIGIN + "/__pk_file__/" + U + "1/small");
  assert.equal(hit.headers.get("x-pk-v"), "A", "still labelled as what it is");
  const [meta] = await w.api.packs.list();
  assert.equal(meta.complete, false, "the refresh is still to do");
  // Back online: the next run fetches B.
  offline = false;
  w.fetched.length = 0;
  const again = await w.api.packs.download(manifest([F(U + "1", "small", "B")]), { pauseMs: 0 });
  assert.equal(again.ok, true);
  assert.equal(again.fetched, 1);
});

test("confirm: a pack is complete only once the page says it can use it", async () => {
  const w = page();
  const m = manifest([F(U + "1", "small", "a")]);
  const r = await w.api.packs.download(m, { pauseMs: 0, confirm: () => Promise.resolve(false) });
  assert.deepEqual([r.ok, r.reason], [false, "not_ready"]);
  assert.equal((await w.api.packs.list())[0].complete, false);
  const thrown = await w.api.packs.download(m, { pauseMs: 0, confirm: () => { throw new Error("no worker"); } });
  assert.deepEqual([thrown.ok, thrown.reason], [false, "not_ready"]);
  w.fetched.length = 0;
  const ok = await w.api.packs.download(m, { pauseMs: 0, confirm: () => Promise.resolve(true) });
  assert.equal(ok.ok, true);
  assert.equal(ok.fetched, 0, "the files were already in");
  assert.equal((await w.api.packs.list())[0].complete, true);
});

test("confirm is not asked when a file failed", async () => {
  const w = page({ fail: (u) => u.includes(U + "2") });
  let asked = 0;
  const r = await w.api.packs.download(manifest([F(U + "1", "small", "a"), F(U + "2", "small", "a")]),
    { pauseMs: 0, confirm: () => { asked++; return true; } });
  assert.equal(r.reason, "some_failed");
  assert.equal(asked, 0);
});

test("person(): the marker's, never the anonymous partition", () => {
  assert.equal(page().api.person(), "u1");
  assert.equal(page({ marker: false }).api.person(), null);
});

"use strict";

// Logging out takes the device's offline copies with it
// (priv/static/assets/phoenix_kit.js: PhoenixKitOffline sources, the logout
// guard, the Etcher source, and window.PhoenixKitConfirm.ask). A click on a
// link to /users/log-out is held while every source is asked; unsent changes
// are asked about in the kit's dialog; then everything is forgotten and the
// same click goes on to phoenix_html's data-method.
//
// Run: mix test.js

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const { createDom } = require("./support/mini_dom.cjs");

const noop = () => {};
const dom = createDom();
const { window, document, body, el, log } = dom;

// Browser storage the Etcher source looks at.
const idb = { names: [], deleted: [], databases: () => Promise.resolve(idb.names.map((name) => ({ name }))),
  deleteDatabase(name) { idb.deleted.push(name); idb.names = idb.names.filter((n) => n !== name); const req = {}; setTimeout(() => req.onsuccess && req.onsuccess(), 0); return req; } };
const cacheStore = { names: [], keys: () => Promise.resolve(cacheStore.names.slice()), delete(k) { cacheStore.names = cacheStore.names.filter((n) => n !== k); return Promise.resolve(true); } };
const workers = { regs: [] };

const storage = { getItem: () => null, setItem: noop, removeItem: noop, key: () => null, length: 0 };
Object.assign(window, {
  PhoenixKitHooks: {},
  matchMedia: () => ({ matches: false, addEventListener: noop, removeEventListener: noop }),
  localStorage: storage,
  sessionStorage: storage,
  location: { href: "http://localhost/admin", reload: noop, pathname: "/admin" },
  navigator: { userAgent: "node", serviceWorker: { getRegistrations: () => Promise.resolve(workers.regs.slice()) } },
  document,
  setTimeout,
  clearTimeout,
  requestAnimationFrame: (fn) => fn(),
  URL,
  indexedDB: idb,
  caches: cacheStore,
});
document.readyState = "complete";
document.createTextNode = (t) => ({ textContent: t });
global.window = window;
global.document = document;
global.localStorage = storage;
Object.defineProperty(global, "navigator", { value: window.navigator, configurable: true });
global.indexedDB = idb;
global.caches = cacheStore;
global.CustomEvent = dom.CustomEvent;

const { offline } = require("../../priv/static/assets/phoenix_kit.js");

// phoenix_html: a data-method link becomes a form post.
window.addEventListener("click", (e) => {
  if (e.defaultPrevented) return;
  const a = e.target.closest("[data-method]");
  if (a) { log.push(a.getAttribute("data-method") + " " + a.getAttribute("data-to")); e.preventDefault(); }
});

const tick = (ms) => new Promise((r) => setTimeout(r, ms || 5));
const settle = async () => { for (let i = 0; i < 6; i++) await tick(); };
const dialog = () => document.querySelector("[data-pk-confirm-dialog]");
const okBtn = () => dialog().querySelector("[data-pk-confirm-ok]");
const cancelBtn = () => dialog().querySelector("[data-pk-confirm-cancel]");

function logoutLink(href) {
  href = href || "/users/log-out";
  return body.appendChild(el("a", { href, "data-method": "delete", "data-to": href, "data-csrf": "t" }, "Log out"));
}

let builtins = null;
const forgotten = [];
// Replace every source with fakes: { name: { kept, pending } }.
function fakeSources(spec) {
  const api = window.PhoenixKitOffline;
  if (!builtins) builtins = api._sources();
  forgotten.length = 0;
  Object.keys(api._sources()).forEach((name) => api.source(name, { kept: () => Promise.resolve(false), pending: () => Promise.resolve(0), forget: () => Promise.resolve() }));
  Object.entries(spec).forEach(([name, s]) => api.source(name, {
    kept: () => Promise.resolve(s.kept !== false),
    pending: s.pending,
    forget: () => { forgotten.push(name); return Promise.resolve(); }
  }));
}

function reset() {
  log.length = 0;
  body.children.slice().forEach((c) => c.remove());
  document.documentElement.removeAttribute("lang");
}

test("the Etcher source registers itself after the bundle runs", async () => {
  await settle();
  assert.deepEqual(Object.keys(window.PhoenixKitOffline._sources()).sort(), ["caches", "etcher", "outbox"]);
});

test("a device that keeps nothing logs out with no question", async () => {
  reset();
  fakeSources({ notes: { kept: false, pending: () => Promise.resolve(5) } });
  logoutLink().click({ detail: 1 });
  assert.deepEqual(log, [], "held while the sources are asked");
  await settle();
  assert.equal(dialog(), null);
  assert.deepEqual(forgotten, [], "nothing to forget: straight on");
  assert.deepEqual(log, ["delete /users/log-out"]);
});

test("kept but nothing unsent: forgotten, then the logout, no question", async () => {
  reset();
  fakeSources({ notes: { pending: () => Promise.resolve(0) } });
  logoutLink().click({ detail: 1 });
  await settle();
  assert.equal(dialog(), null);
  assert.ok(forgotten.includes("notes"));
  assert.deepEqual(log, ["delete /users/log-out"]);
});

test("unsent changes are asked about; Cancel stays signed in and keeps them", async () => {
  reset();
  fakeSources({ etcherish: { pending: () => Promise.resolve(2) }, notes: { pending: () => Promise.resolve(1) } });
  logoutLink().click({ detail: 1 });
  await settle();
  assert.ok(dialog(), "the kit's dialog");
  assert.equal(dialog().querySelector("h3").textContent, "Log out and delete unsent changes?");
  assert.match(dialog().querySelector("p").textContent, /not sent yet: 3\./);
  assert.equal(okBtn().textContent, "Log out and delete");
  assert.match(okBtn().className, /btn-error/, "red: it deletes");
  assert.equal(cancelBtn().textContent, "Cancel");
  cancelBtn().click();
  await settle();
  assert.deepEqual(log, [], "still signed in");
  assert.deepEqual(forgotten, [], "nothing forgotten");
});

test("confirming forgets everything, then logs out", async () => {
  reset();
  fakeSources({ notes: { pending: () => Promise.resolve(4) }, other: { kept: false, pending: () => Promise.resolve(0) } });
  const a = logoutLink("/users/log-out?all=1");
  a.click({ detail: 1 });
  await settle();
  okBtn().click();
  await settle();
  assert.deepEqual(forgotten.sort(), ["notes", "other"], "every source, kept or not");
  assert.deepEqual(log, ["delete /users/log-out?all=1"]);
});

test("a source that cannot count makes the question say 'may'", async () => {
  reset();
  fakeSources({ notes: { pending: () => Promise.reject(new Error("no")) } });
  logoutLink().click({ detail: 1 });
  await settle();
  assert.match(dialog().querySelector("p").textContent, /may not be sent yet/);
  cancelBtn().click();
  await settle();
});

test("the question in the page's language", async () => {
  reset();
  document.documentElement.setAttribute("lang", "de-AT");
  fakeSources({ notes: { pending: () => Promise.resolve(1) } });
  logoutLink("/de/users/log-out").click({ detail: 1 });
  await settle();
  assert.equal(dialog().querySelector("h3").textContent, "Abmelden und nicht gesendete Änderungen löschen?");
  assert.match(dialog().querySelector("p").textContent, /Änderungen: 1\./);
  assert.equal(cancelBtn().textContent, "Abbrechen");
  okBtn().click();
  await settle();
  assert.deepEqual(log, ["delete /de/users/log-out"]);
});

test("other links, and a modified click (new tab), are left alone", async () => {
  reset();
  fakeSources({ notes: { pending: () => Promise.resolve(1) } });
  const other = body.appendChild(el("a", { href: "/users/settings", "data-method": "delete", "data-to": "/users/settings" }));
  other.click({ detail: 1 });
  assert.deepEqual(log, ["delete /users/settings"]);
  log.length = 0;
  logoutLink().click({ detail: 1, ctrlKey: true });
  await settle();
  assert.equal(dialog(), null);
});

test("PhoenixKitConfirm.ask resolves the answer; a second question while one is open is false", async () => {
  reset();
  const first = window.PhoenixKitConfirm.ask({ text: "Sure?", title: "T", confirm: "Yes" });
  const second = await window.PhoenixKitConfirm.ask({ text: "Also?" });
  assert.equal(second, false);
  assert.equal(okBtn().textContent, "Yes");
  okBtn().click();
  assert.equal(await first, true);
  const third = window.PhoenixKitConfirm.ask({ text: "Again?" });
  cancelBtn().click();
  assert.equal(await third, false);
});

// ── the built-in sources ────────────────────────────────────────────────────

test("Etcher source: kept when its database, a cache or its worker is there", async () => {
  const src = builtins.etcher;
  idb.names = []; cacheStore.names = []; workers.regs = [];
  assert.equal(await src.kept(), false);
  idb.names = ["etcher-offline"];
  assert.equal(await src.kept(), true);
  idb.names = []; cacheStore.names = ["etcher-offline-v1"];
  assert.equal(await src.kept(), true);
  cacheStore.names = []; workers.regs = [{ active: { scriptURL: "http://localhost/phoenix_kit/assets/etcher-offline-sw.js" }, unregister: noop }];
  assert.equal(await src.kept(), true);
  workers.regs = [{ active: { scriptURL: "http://localhost/push/sw.js" } }];
  assert.equal(await src.kept(), false, "another worker is not Etcher's");
});

test("Etcher source: forgets without loading Etcher, or through Etcher when it is on the page", async () => {
  const src = builtins.etcher;
  let unregistered = 0;
  idb.names = ["etcher-offline", "pk-offline"]; idb.deleted = [];
  cacheStore.names = ["etcher-offline-v1", "pk-shell:u1", "other"];
  workers.regs = [{ active: { scriptURL: "/assets/etcher-offline-sw.js" }, unregister: () => { unregistered++; return Promise.resolve(true); } },
    { active: { scriptURL: "/push/sw.js" }, unregister: () => { throw new Error("not this one"); } }];
  await src.forget();
  assert.deepEqual(idb.deleted, ["etcher-offline"]);
  assert.deepEqual(cacheStore.names, ["pk-shell:u1", "other"]);
  assert.equal(unregistered, 1);

  let viaEtcher = 0;
  window.Etcher = { offline: { forget: () => { viaEtcher++; return Promise.resolve(); }, pending: () => Promise.resolve(7) } };
  idb.names = ["etcher-offline"];
  await src.forget();
  assert.equal(viaEtcher, 1, "Etcher's own forget closes its database first");
  assert.equal(await src.pending(), 7, "counted by Etcher");
  idb.names = [];
  assert.equal(await src.pending(), 0, "no database: nothing to count, Etcher not needed");
  delete window.Etcher;
});

test("caches source: only caches named pk-…", async () => {
  const src = builtins.caches;
  cacheStore.names = ["etcher-offline-v1", "other"];
  assert.equal(await src.kept(), false);
  cacheStore.names = ["pk-shell:u1", "pk-pack:media:f1", "other"];
  assert.equal(await src.kept(), true);
  await src.forget();
  assert.deepEqual(cacheStore.names, ["other"]);
});

// ── the page after a logout ─────────────────────────────────────────────────

test("the wipe cookie forgets every source once they have registered", async () => {
  const page = createDom();
  page.document.cookie = "pk_offline_wipe=1";
  page.document.readyState = "complete";
  Object.assign(page.window, { document: page.document, setTimeout, clearTimeout, localStorage: storage, location: { href: "http://localhost/" } });
  const dropped = [];
  const api = offline.create(page.window, { backend: { close: () => Promise.resolve(), drop: () => { dropped.push("outbox"); return Promise.resolve(); } } });
  const gone = [];
  api.source("module", { kept: () => Promise.resolve(true), forget: () => { gone.push("module"); return Promise.resolve(); } });
  await settle();
  assert.ok(dropped.length >= 1, "the outbox");
  assert.deepEqual(gone, ["module"], "a source registered after the bundle ran");

  const quiet = createDom();
  quiet.document.readyState = "complete";
  Object.assign(quiet.window, { document: quiet.document, setTimeout, clearTimeout, localStorage: storage, location: { href: "http://localhost/" } });
  const api2 = offline.create(quiet.window, { backend: null });
  const gone2 = [];
  api2.source("module", { forget: () => { gone2.push(1); return Promise.resolve(); } });
  await settle();
  assert.deepEqual(gone2, [], "no logout, nothing forgotten");
});

// ── the words ───────────────────────────────────────────────────────────────

test("the logout words match the .po files, in every kit language", () => {
  const dir = path.join(__dirname, "..", "..", "priv", "gettext");
  const W = offline.logoutWords;
  const msg = (po, id) => {
    const esc = id.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const m = po.match(new RegExp('\\nmsgid "' + esc + '"\\nmsgstr "([^"]*)"'));
    return m && m[1];
  };
  const pot = fs.readFileSync(path.join(dir, "default.pot"), "utf8");
  W.en.forEach((id) => assert.ok(pot.includes('msgid "' + id + '"'), "in the .pot: " + id));
  for (const lang of Object.keys(W)) {
    if (lang === "en") continue;
    const po = fs.readFileSync(path.join(dir, lang, "LC_MESSAGES", "default.po"), "utf8");
    assert.deepEqual(W[lang], W.en.map((id) => msg(po, id)), lang);
  }
  const langs = fs.readdirSync(dir).filter((d) => fs.statSync(path.join(dir, d)).isDirectory());
  assert.deepEqual(Object.keys(W).sort(), langs.sort(), "every kit language");
  const ex = fs.readFileSync(path.join(__dirname, "..", "..", "lib", "phoenix_kit", "offline.ex"), "utf8");
  W.en.forEach((id) => assert.ok(ex.includes('"' + id + '"'), "extracted from offline.ex: " + id));
});

// ── the worker, from the page ───────────────────────────────────────────────

function workerPage(opts) {
  opts = opts || {};
  const page = createDom();
  page.document.readyState = "complete";
  const posted = [];
  const registered = [];
  const listeners = [];
  const active = {
    postMessage(msg) {
      posted.push(msg);
      const reply = opts.reply && opts.reply(msg);
      if (reply) setTimeout(() => listeners.slice().forEach((fn) => fn({ data: reply, source: active })), 1);
    }
  };
  const container = {
    register: (url, o) => { registered.push([url, o]); return Promise.resolve({}); },
    ready: Promise.resolve({ active }),
    addEventListener: (t, fn) => listeners.push(fn),
    removeEventListener: (t, fn) => { const i = listeners.indexOf(fn); if (i >= 0) listeners.splice(i, 1); },
  };
  Object.assign(page.window, {
    document: page.document, setTimeout, clearTimeout, localStorage: storage, URL,
    location: { href: "http://localhost/phoenix_kit/admin/media?file=1", origin: "http://localhost" },
    navigator: { serviceWorker: opts.noWorker ? undefined : container },
  });
  if (opts.marker !== false) {
    page.body.appendChild(page.el("div", Object.assign({ "data-pk-offline": "", "data-pk-offline-user": "u1" }, opts.sw === false ? {} : { "data-pk-offline-sw": "/phoenix_kit/assets/etcher-offline-sw.js" })));
  }
  page.body.appendChild(page.el("script", { src: "/assets/app.js" }));
  page.body.appendChild(page.el("script", { src: "https://cdn.example/x.js" }));
  page.body.appendChild(page.el("link", { rel: "stylesheet", href: "/assets/app.css" }));
  page.body.appendChild(page.el("link", { rel: "icon", href: "/favicon.ico" }));
  const api = offline.create(page.window, { backend: null });
  return { api, posted, registered, page };
}

test("worker.pageFiles: the page's own scripts and styles, not other origins", () => {
  const { api } = workerPage();
  assert.deepEqual(api.worker.pageFiles(), ["http://localhost/assets/app.js", "http://localhost/assets/app.css"]);
});

test("worker.pageFiles includes stylesheet tokens and scripts under SVG noscript", () => {
  const { api, page } = workerPage();
  page.body.appendChild(page.el("link", { rel: "preload\tStyleSheet ", href: "/theme" }));
  page.body.appendChild(page.el("link", { rel: "not-stylesheet", href: "/ignore" }));
  const parent = page.el("noscript", {});
  const child = page.el("script", { href: "/svg" });
  parent.namespaceURI = child.namespaceURI = "http://www.w3.org/2000/svg";
  parent.appendChild(child);
  page.body.appendChild(parent);
  assert.deepEqual(api.worker.pageFiles().slice(2), ["http://localhost/theme", "http://localhost/svg"]);
});

test("worker.keepPage collects SVG scripts by href or xlink:href without Resource Timing", async () => {
  const { api, page, posted } = workerPage({ reply: m => ({ type: "pk-offline:shell-kept", requestId: m.requestId }) });
  for (const attrs of [
    { href: "/icon", src: "/ignore.js", "xlink:href": "/fallback" },
    { "xlink:href": "/legacy" },
    { href: "https://assets.example/widget", "data-pk-offline-required": "" }
  ]) {
    const script = page.el("script", attrs);
    script.namespaceURI = "http://www.w3.org/2000/svg";
    page.body.appendChild(script);
  }
  page.body.appendChild(page.el("script", { href: "/not-a-script.js" }));
  await api.worker.keepPage([]);
  assert.deepEqual(posted[0].urls, [
    "http://localhost/assets/app.js", "http://localhost/assets/app.css",
    "http://localhost/icon", "http://localhost/legacy", "https://assets.example/widget"
  ]);
});

test("worker.keepPage registers the marker's worker for the site and asks it to keep the page", async () => {
  const { api, posted, registered } = workerPage({ reply: (m) => m.type === "pk-offline:shell" && { type: "pk-offline:shell-kept", kept: 3, failed: 0 } });
  const r = await api.worker.keepPage(["http://localhost/assets/vendor/lib/fresco.js"]);
  assert.deepEqual(registered, [["/phoenix_kit/assets/etcher-offline-sw.js", { scope: "/" }]]);
  assert.equal(posted[0].type, "pk-offline:shell");
  assert.equal(posted[0].page, "http://localhost/phoenix_kit/admin/media?file=1");
  assert.deepEqual(posted[0].urls, ["http://localhost/assets/app.js", "http://localhost/assets/app.css", "http://localhost/assets/vendor/lib/fresco.js"]);
  assert.deepEqual(posted[0].optional, ["https://cdn.example/x.js"], "another origin's script: kept when it comes, not counted");
  assert.equal(r.kept, 3);
});

test("worker.keepPage matches concurrent replies and sends the names of the requested libraries", async () => {
  const { api, page, posted } = workerPage({ reply: m => ({
    type: "pk-offline:shell-kept", requestId: m.requestId, kept: m.urls.some(url => url.includes("admin-v1")) ? 3 : 2
  }) });
  page.window.PHOENIX_KIT_LIBS = { admin: { file: "admin-v1.js" }, other: { file: "unused.js" } };
  const replies = await Promise.all([api.worker.keepPage([]), api.worker.keepPage(["https://cdn.example/admin-v1.js?vsn=d"])]);
  assert.deepEqual(replies.map(r => r.kept), [2, 3]);
  assert.deepEqual(posted[1].files, { admin: "admin-v1.js" });
  assert.deepEqual(posted[1].kitOrigins, ["https://cdn.example"]);
});

test("worker.keepPage: the kit's assets on another origin are counted, and the page's files of that origin with them", async () => {
  const { api, posted } = workerPage({ reply: (m) => m.type === "pk-offline:shell" && { type: "pk-offline:shell-kept", kept: 5, failed: 0 } });
  await api.worker.keepPage(["https://cdn.example/lib/phoenix_kit_admin-1.js"]);
  assert.deepEqual(posted[0].urls, [
    "http://localhost/assets/app.js", "https://cdn.example/x.js", "http://localhost/assets/app.css",
    "https://cdn.example/lib/phoenix_kit_admin-1.js"
  ]);
  assert.deepEqual(posted[0].optional, []);
});

// Codex, 3.13.0 verification: phoenix_kit.js served from its own origin
// failed to download for offline use and the folder was still ready.
test("worker.keepPage: the script the kit ran from is counted, wherever it lives", async () => {
  const { api, posted, page } = workerPage({ reply: (m) => m.type === "pk-offline:shell" && { type: "pk-offline:shell-kept", kept: 4, failed: 0 } });
  page.window.PhoenixKitInternals = { kitScript: "https://js.example/phoenix_kit.js" };
  page.body.appendChild(page.el("script", { src: "https://js.example/phoenix_kit.js" }));
  await api.worker.keepPage(["http://localhost/assets/vendor/lib/fresco.js"]);
  assert.ok(posted[0].urls.includes("https://js.example/phoenix_kit.js"));
  assert.deepEqual(posted[0].optional, ["https://cdn.example/x.js"], "an unrelated origin stays optional");
});

// Codex, 3.13.0 verification: in a module (an import, <script
// type="module">) currentScript is null, so the kit's script was unknown; a
// native import had no tag at all; the install facts on their own origin
// were optional. Each was missing from a folder marked ready.
test("worker.keepPage: what a module imported (Resource Timing) is kept, and counted on the page's origin", async () => {
  const { api, posted, page } = workerPage({ reply: (m) => m.type === "pk-offline:shell" && { type: "pk-offline:shell-kept", kept: 5, failed: 0 } });
  page.window.PhoenixKitInternals = {};
  page.window.performance = { getEntriesByType: (t) => t !== "resource" ? [] : [
    { name: "http://localhost/assets/phoenix_kit.js", initiatorType: "script" },
    { name: "http://localhost/assets/chunk-ABC.js?vsn=d", initiatorType: "other" },
    { name: "https://ads.example/more.js", initiatorType: "script" },
    { name: "http://localhost/api/thing.js", initiatorType: "fetch" },
    { name: "http://localhost/images/a.png", initiatorType: "img" }
  ] };
  await api.worker.keepPage([]);
  const { urls, optional } = posted[0];
  assert.ok(urls.includes("http://localhost/assets/phoenix_kit.js"), "the import of a module");
  assert.ok(urls.includes("http://localhost/assets/chunk-ABC.js?vsn=d"));
  assert.ok(optional.includes("https://ads.example/more.js"), "another origin's import stays optional");
  assert.ok(!urls.concat(optional).some((u) => /thing\.js|a\.png/.test(u)), "a fetch() and a picture are not the page's scripts");
});

test("worker.keepPage: the kit's own files are counted by name on any origin, and tags the host marks", async () => {
  const { api, posted, page } = workerPage({ reply: (m) => m.type === "pk-offline:shell" && { type: "pk-offline:shell-kept", kept: 6, failed: 0 } });
  page.window.PhoenixKitInternals = {};
  page.body.appendChild(page.el("script", { type: "module", src: "https://js.example/phoenix_kit-0123456789abcdef0123456789abcdef.js" }));
  page.body.appendChild(page.el("script", { src: "https://facts.example/assets/vendor/phoenix_kit_modules.js" }));
  page.body.appendChild(page.el("script", { src: "https://static.example/app.js", "data-pk-offline-required": "" }));
  await api.worker.keepPage([]);
  const { urls, optional } = posted[0];
  for (const u of ["https://js.example/phoenix_kit-0123456789abcdef0123456789abcdef.js",
    "https://facts.example/assets/vendor/phoenix_kit_modules.js", "https://static.example/app.js"]) {
    assert.ok(urls.includes(u), u + " is required");
  }
  assert.deepEqual(optional, ["https://cdn.example/x.js"]);
});

test("the kit's script is known when it runs as a module (no currentScript): from the stack", () => {
  const { createEnv } = require("./support/pk_env.cjs");
  const asModule = createEnv({ facts: {} });
  asModule.load("phoenix_kit.js", { module: true, src: "https://js.example/assets/phoenix_kit.js" });
  assert.equal(asModule.window.PhoenixKitInternals.kitScript, "https://js.example/assets/phoenix_kit.js");
  const asTag = createEnv({ facts: {} });
  asTag.load("phoenix_kit.js", { src: "https://app.test/assets/vendor/phoenix_kit.js" });
  assert.equal(asTag.window.PhoenixKitInternals.kitScript, "https://app.test/assets/vendor/phoenix_kit.js");
});

// The worker has no HTML parser: before keeping a page it asks the tab, which
// parses that HTML into an inert <template> and answers with the files it
// names, read the way it reads its own page.
const XHTML = "http://www.w3.org/1999/xhtml";
function freshPage(page, build) {
  const fresh = createDom();
  const el = (tag, attrs, text, ns) => {
    const n = fresh.el(tag, attrs, text);
    n.namespaceURI = ns || XHTML;
    return n;
  };
  build(el).forEach((n) => fresh.body.appendChild(n));
  const read = [];
  const make = page.document.createElement;
  page.document.createElement = (tag) => {
    if (tag !== "template") return make(tag);
    return { set innerHTML(html) { read.push(html); }, content: fresh.document };
  };
  return read;
}

test("worker.keepPage: the tab reads the page the worker asks about into a template", async () => {
  const facts = 'window.PHOENIX_KIT_LIBS={admin:{file:"admin-1.js"}};';
  const asked = { type: "pk-offline:check", check: 7, html: "<html>fresh</html>", url: "http://localhost/phoenix_kit/admin/media?folder=x" };
  let answer;
  const { api, page } = workerPage({ reply: (m) => {
    if (m.type === "pk-offline:shell") return asked;
    if (m.type === "pk-offline:checked") { answer = m; return { type: "pk-offline:shell-kept", kept: 1, failed: 0 }; }
  } });
  const read = freshPage(page.window, (el) => {
    const noscript = el("noscript", {});
    noscript.appendChild(el("base", { href: "/nojs/" }));
    noscript.appendChild(el("link", { rel: "stylesheet", href: "/nojs.css" }));
    noscript.appendChild(el("script", { src: "/nojs.js" }));
    return [
      noscript,
      el("base", { href: "/svg/" }, "", "http://www.w3.org/2000/svg"),
      el("script", { src: "early.js" }),
      el("base", { href: "/phoenix_kit/" }),
      el("base", { href: "/second/" }),
      el("script", { src: "app-2.js" }),
      el("script", { href: "/icon" }, "", "http://www.w3.org/2000/svg"),
      el("script", { src: "https://ads.example/x.js", "data-pk-offline-required": "" }),
      el("link", { rel: "stylesheet", href: "/a.css" }),
      el("script", {}, facts),
      el("script", {}, "console.log(1)"),
    ];
  });
  page.window.performance = { getEntriesByType: () => [{ name: "http://localhost/assets/only-this-tab.js", initiatorType: "script" }] };
  await api.worker.keepPage([]);
  assert.deepEqual(read, ["<html>fresh</html>"]);
  assert.equal(answer.check, 7);
  assert.deepEqual(answer.files.slice().sort(), [
    "http://localhost/a.css", "http://localhost/icon", "http://localhost/phoenix_kit/admin/early.js",
    "http://localhost/phoenix_kit/app-2.js", "https://ads.example/x.js"
  ], "read from the first HTML <base> outside <noscript>; not what is inside <noscript>; nothing from this tab's Resource Timing");
  assert.deepEqual(answer.marked, ["https://ads.example/x.js"]);
  assert.deepEqual(answer.inline, [facts]);
});

test("worker.keepPage: a page the tab cannot read is answered with no lists (the worker refuses)", async () => {
  let answer;
  const { api, page } = workerPage({ reply: (m) => {
    if (m.type === "pk-offline:shell") return { type: "pk-offline:check", check: 3, html: "x", url: "http://localhost/p" };
    if (m.type === "pk-offline:checked") { answer = m; return { type: "pk-offline:shell-kept", kept: 0, failed: 1, reason: "reload" }; }
  } });
  const make = page.window.document.createElement;
  page.window.document.createElement = (tag) => {
    if (tag === "template") throw new Error("no parser");
    return make(tag);
  };
  const r = await api.worker.keepPage([]);
  assert.deepEqual(answer, { type: "pk-offline:checked", check: 3 });
  assert.equal(r.reason, "reload");
});

test("worker: no marker, no worker URL or no service workers: nothing registered, null", async () => {
  for (const opts of [{ marker: false }, { sw: false }, { noWorker: true }]) {
    const { api, registered } = workerPage(opts);
    assert.equal(await api.worker.keepPage(), null);
    assert.deepEqual(registered, []);
  }
});

test("worker.whoami answers the worker's person", async () => {
  const { api } = workerPage({ reply: (m) => m.type === "pk-offline:whoami" && { type: "pk-offline:you", user: "u1" } });
  assert.equal(await api.worker.whoami(), "u1");
});

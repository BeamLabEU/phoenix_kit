"use strict";

// Unit tests for the offline foundation in priv/static/assets/phoenix_kit.js
// (window.PhoenixKitOffline): the connection status, the unsent-work guard
// and the outbox store, each on a fake page built here, the store over an
// injected memory backend instead of IndexedDB.
//
// Run: mix test.js
const test = require("node:test");
const assert = require("node:assert/strict");

const noop = () => {};

// ── A fake page ─────────────────────────────────────────────────────────────

function cookieJar() {
  const jar = new Map();
  return {
    jar,
    get() { return Array.from(jar, ([k, v]) => k + "=" + v).join("; "); },
    set(str) {
      const [pair, ...attrs] = String(str).split(";");
      const i = pair.indexOf("=");
      const name = pair.slice(0, i).trim();
      const value = pair.slice(i + 1).trim();
      const gone = attrs.some((a) => /^\s*max-age=0\s*$/i.test(a));
      if (gone) jar.delete(name); else jar.set(name, value);
    },
  };
}

function makePage(opts) {
  opts = opts || {};
  const timers = [];
  let clock = 0;
  const observers = [];
  const all = [];
  const winListeners = {};
  const docListeners = {};
  const cookies = cookieJar();
  if (opts.cookie) opts.cookie.split(";").forEach((c) => cookies.set(c));

  function el(attrs, parent) {
    const classes = new Set();
    const e = {
      attrs: Object.assign({}, attrs || {}),
      parent: parent || null,
      isConnected: true,
      events: [],
      classList: {
        contains: (c) => classes.has(c),
        add: (...cs) => { cs.forEach((c) => classes.add(c)); notify(e); },
        remove: (...cs) => { cs.forEach((c) => classes.delete(c)); notify(e); },
      },
      getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; },
      setAttribute(k, v) { this.attrs[k] = String(v); },
      removeAttribute(k) { delete this.attrs[k]; },
      hasAttribute(k) { return k in this.attrs; },
      closest(sel) {
        const name = sel.replace(/^\[|\]$/g, "");
        for (let n = this; n; n = n.parent) if (n.hasAttribute(name)) return n;
        return null;
      },
      dispatchEvent(ev) { this.events.push(ev); return true; },
    };
    all.push(e);
    return e;
  }

  function notify(target) {
    observers.forEach((o) => { if (o.target === target) o.cb([{ target }]); });
  }

  const html = el({});
  const document = {
    documentElement: html,
    readyState: "complete",
    get cookie() { return cookies.get(); },
    set cookie(v) { cookies.set(v); },
    querySelector(sel) {
      const names = sel.split(",").map((s) => s.trim().replace(/^\[|\]$/g, ""));
      return all.find((e) => e.isConnected && e !== html && names.some((n) => e.hasAttribute(n))) || null;
    },
    addEventListener(n, fn, capture) { (docListeners[n] = docListeners[n] || []).push({ fn, capture: !!capture }); },
    removeEventListener(n, fn) { docListeners[n] = (docListeners[n] || []).filter((l) => l.fn !== fn); },
  };

  class CustomEvent {
    constructor(type, init) { this.type = type; this.detail = init && init.detail; }
  }

  class MutationObserver {
    constructor(cb) { this.cb = cb; this.target = null; observers.push(this); }
    observe(t) { this.target = t; }
    disconnect() { this.target = null; }
  }

  const window = {
    document,
    navigator: { onLine: opts.onLine !== false },
    location: { protocol: "http:" },
    CustomEvent,
    MutationObserver,
    addEventListener(n, fn) { (winListeners[n] = winListeners[n] || []).push(fn); },
    removeEventListener(n, fn) { winListeners[n] = (winListeners[n] || []).filter((f) => f !== fn); },
    dispatchEvent(ev) { (winListeners[ev.type] || []).slice().forEach((f) => f(ev)); return true; },
    setTimeout(fn, ms) { const t = { fn, at: clock + ms, id: timers.length + 1 }; timers.push(t); return t.id; },
    clearTimeout(id) { const i = timers.findIndex((t) => t.id === id); if (i !== -1) timers.splice(i, 1); },
  };

  function advance(ms) {
    const until = clock + ms;
    for (;;) {
      timers.sort((a, b) => a.at - b.at);
      const t = timers[0];
      if (!t || t.at > until) break;
      timers.shift();
      clock = t.at;
      t.fn();
    }
    clock = until;
  }

  function fireDoc(type, target) {
    const ev = { type, target };
    (docListeners[type] || []).slice().forEach((l) => l.fn(ev));
  }

  function fireWin(type, ev) { window.dispatchEvent(Object.assign({ type }, ev || {})); }

  return { window, document, html, el, advance, fireDoc, fireWin, winListeners, docListeners, cookies, now: () => clock };
}

function memoryBackend() {
  const m = new Map();
  return {
    m,
    dropped: 0,
    async entry(id, change) { return change(m.get(id), this); },
    async partition(part, change) {
      return change(Array.from(m.values()).filter((r) => r.part === part), this);
    },
    put(rec) { m.set(rec.id, rec); },
    delete(id) { m.delete(id); },
    close: () => Promise.resolve(),
    drop() { this.dropped++; m.clear(); return Promise.resolve(); },
  };
}

// The bundle needs a window to load (the stubs of form_draft.test.cjs); the
// tests build their own pages.
function stubElement() {
  return {
    style: {}, dataset: {},
    classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
    setAttribute: noop, getAttribute: () => null, removeAttribute: noop,
    appendChild: noop, remove: noop, addEventListener: noop, removeEventListener: noop,
    querySelector: () => null, querySelectorAll: () => [],
  };
}
const memStorage = { getItem: () => null, setItem: noop, removeItem: noop };
global.document = {
  documentElement: stubElement(), head: stubElement(), body: stubElement(),
  createElement: stubElement, createTextNode: () => ({}),
  getElementById: () => null, querySelector: () => null, querySelectorAll: () => [],
  addEventListener: noop, removeEventListener: noop, cookie: "",
};
global.window = {
  addEventListener: noop, removeEventListener: noop,
  matchMedia: () => ({ matches: false, addEventListener: noop, removeEventListener: noop }),
  localStorage: memStorage, sessionStorage: memStorage,
  location: { href: "http://localhost/", pathname: "/", reload: noop },
  navigator: { userAgent: "node" }, document: global.document, setTimeout, clearTimeout,
};
global.localStorage = memStorage;
global.sessionStorage = memStorage;
const off = require("../../priv/static/assets/phoenix_kit.js").offline;

test("the bundle installs window.PhoenixKitOffline", () => {
  assert.equal(typeof global.window.PhoenixKitOffline.store, "function");
  assert.equal(typeof global.window.PhoenixKitOffline.connection.watch, "function");
});

// ── Connection ──────────────────────────────────────────────────────────────

test("lvState reads LiveView's classes", () => {
  const p = makePage();
  const e = p.el({});
  assert.equal(off.lvState(null), null);
  assert.equal(off.lvState(e), "pending");
  e.classList.add("phx-loading");
  assert.equal(off.lvState(e), "pending");
  e.classList.add("phx-error", "phx-client-error");
  assert.equal(off.lvState(e), "reconnecting");
  e.classList.remove("phx-error", "phx-client-error", "phx-loading");
  e.classList.add("phx-server-error");
  assert.equal(off.lvState(e), "reconnecting");
  e.classList.remove("phx-server-error");
  e.classList.add("phx-connected");
  assert.equal(off.lvState(e), "online");
});

test("connectionState: the browser's offline wins, a page with no LiveView follows the browser", () => {
  assert.equal(off.connectionState(false, "online", false), "offline");
  assert.equal(off.connectionState(true, null, true), "online");
  assert.equal(off.connectionState(true, "online", false), "online");
  assert.equal(off.connectionState(true, "reconnecting", false), "reconnecting");
  assert.equal(off.connectionState(true, "pending", false), "online");
  assert.equal(off.connectionState(true, "pending", true), "reconnecting");
});

test("the class names it reads are the ones LiveView sets", () => {
  const src = require("fs").readFileSync(require("path").join(__dirname, "..", "..", "deps", "phoenix_live_view", "priv", "static", "phoenix_live_view.js"), "utf8");
  ["phx-connected", "phx-loading", "phx-error", "phx-client-error", "phx-server-error"].forEach((c) => {
    assert.ok(src.includes('"' + c + '"'), c);
  });
});

test("a page that does not opt in gets no attribute and no connection listeners", () => {
  const p = makePage();
  const root = p.el({ "data-phx-main": "" });
  root.classList.add("phx-connected");
  off.create(p.window, { backend: null });
  assert.equal(p.html.getAttribute("data-pk-connection"), null);
  assert.equal(p.winListeners.online, undefined);
  assert.equal(p.winListeners.beforeunload, undefined);
});

test("opted in: online, reconnecting when the socket drops, offline when the browser says so", () => {
  const p = makePage();
  const root = p.el({ "data-phx-main": "" });
  p.el({ "data-pk-connection-watch": "" });
  root.classList.add("phx-connected");
  const events = [];
  p.window.addEventListener("pk:connection", (e) => events.push(e.detail));
  off.create(p.window, { backend: null });
  assert.equal(p.html.getAttribute("data-pk-connection"), "online");

  root.classList.remove("phx-connected");
  root.classList.add("phx-loading", "phx-error", "phx-client-error");
  assert.equal(p.html.getAttribute("data-pk-connection"), "reconnecting");

  p.window.navigator.onLine = false;
  p.fireWin("offline");
  assert.equal(p.html.getAttribute("data-pk-connection"), "offline");

  p.window.navigator.onLine = true;
  p.fireWin("online");
  root.classList.remove("phx-loading", "phx-error", "phx-client-error");
  root.classList.add("phx-connected");
  assert.equal(p.html.getAttribute("data-pk-connection"), "online");
  assert.deepEqual(events.map((d) => d.state), ["online", "reconnecting", "offline", "reconnecting", "online"]);
  assert.equal(events[1].previous, "online");
});

test("a controller page (no LiveView) stays online however long it is open", () => {
  const p = makePage();
  p.el({ "data-pk-connection-watch": "" });
  const api = off.create(p.window, { backend: null });
  p.advance(60000);
  assert.equal(api.connection.state(), "online");
});

test("a view that never joins reads as reconnecting after the wait, online once it joins", () => {
  const p = makePage();
  const root = p.el({ "data-phx-session": "x" });
  root.classList.add("phx-loading");
  p.el({ "data-pk-connection-watch": "" });
  const api = off.create(p.window, { backend: null });
  assert.equal(api.connection.state(), "online");
  p.advance(9999);
  assert.equal(api.connection.state(), "online");
  p.advance(1);
  assert.equal(api.connection.state(), "reconnecting");
  root.classList.remove("phx-loading");
  root.classList.add("phx-connected");
  assert.equal(api.connection.state(), "online");
});

test("a live navigation's new main view is followed", () => {
  const p = makePage();
  const first = p.el({ "data-phx-main": "" });
  first.classList.add("phx-connected");
  const api = off.create(p.window, { backend: null });
  api.connection.watch();
  first.isConnected = false;
  const second = p.el({ "data-phx-main": "" });
  second.classList.add("phx-connected");
  p.fireWin("phx:page-loading-stop");
  second.classList.remove("phx-connected");
  second.classList.add("phx-error", "phx-client-error");
  assert.equal(api.connection.state(), "reconnecting");
});

test("an opt-in that arrives with a live navigation starts the watch", () => {
  const p = makePage();
  const root = p.el({ "data-phx-main": "" });
  root.classList.add("phx-connected");
  off.create(p.window, { backend: null });
  assert.equal(p.html.getAttribute("data-pk-connection"), null);
  p.el({ "data-pk-connection-watch": "" });
  p.fireWin("phx:page-loading-stop");
  assert.equal(p.html.getAttribute("data-pk-connection"), "online");
});

// ── Unsent-work guard ───────────────────────────────────────────────────────

function guardedPage(attrs) {
  const p = makePage();
  const root = p.el({ "data-phx-main": "" });
  root.classList.add("phx-connected");
  const guard = p.el(Object.assign({ "data-pk-unsent-guard": "" }, attrs || {}));
  const input = p.el({}, guard);
  const api = off.create(p.window, { backend: null, now: p.now });
  const drop = () => { root.classList.remove("phx-connected"); root.classList.add("phx-loading", "phx-error", "phx-client-error"); };
  const back = () => { root.classList.remove("phx-loading", "phx-error", "phx-client-error"); root.classList.add("phx-connected"); };
  const unload = () => {
    let prevented = false;
    const ev = { type: "beforeunload", preventDefault() { prevented = true; }, returnValue: undefined };
    (p.winListeners.beforeunload || []).forEach((f) => f(ev));
    return prevented;
  };
  return { p, root, guard, input, api, drop, back, unload };
}

test("an edit while online marks nothing", () => {
  const g = guardedPage();
  g.p.fireDoc("input", g.input);
  assert.equal(g.guard.hasAttribute("data-pk-unsent"), false);
  assert.equal(g.unload(), false);
  assert.equal((g.p.winListeners.beforeunload || []).length, 0);
});

test("an edit with the socket down asks before leaving, until the connection has settled", () => {
  const g = guardedPage();
  g.drop();
  g.p.fireDoc("beforeinput", g.input);
  assert.equal(g.guard.hasAttribute("data-pk-unsent"), true);
  assert.deepEqual(g.guard.events.map((e) => [e.type, e.detail.dirty]), [["pk:unsent", true]]);
  assert.equal(g.unload(), true);

  g.back();
  g.p.advance(2999);
  assert.equal(g.unload(), true);
  g.p.advance(1);
  assert.equal(g.guard.hasAttribute("data-pk-unsent"), false);
  assert.equal(g.unload(), false);
  assert.equal((g.p.winListeners.beforeunload || []).length, 0, "the listener goes with the last dirty element");
  assert.deepEqual(g.guard.events.map((e) => e.detail.dirty), [true, false]);
});

test("dropping again before it settles keeps it dirty", () => {
  const g = guardedPage();
  g.drop();
  g.p.fireDoc("input", g.input);
  g.back();
  g.p.advance(2000);
  g.drop();
  g.p.advance(5000);
  assert.equal(g.guard.hasAttribute("data-pk-unsent"), true);
  g.back();
  g.p.advance(3000);
  assert.equal(g.guard.hasAttribute("data-pk-unsent"), false);
});

test("data-pk-unsent-settle-ms sets the wait; manual waits for pk:unsent-clear", () => {
  const g = guardedPage({ "data-pk-unsent-settle-ms": "500" });
  g.drop();
  g.p.fireDoc("input", g.input);
  g.back();
  g.p.advance(500);
  assert.equal(g.guard.hasAttribute("data-pk-unsent"), false);

  const m = guardedPage({ "data-pk-unsent-settle-ms": "manual" });
  m.drop();
  m.p.fireDoc("input", m.input);
  m.back();
  m.p.advance(600000);
  assert.equal(m.guard.hasAttribute("data-pk-unsent"), true);
  m.p.fireDoc("pk:unsent-clear", m.input);
  assert.equal(m.guard.hasAttribute("data-pk-unsent"), false);
  assert.equal(m.unload(), false);
});

test("settleMs reads the attribute", () => {
  const p = makePage();
  assert.equal(off.settleMs(p.el({})), 3000);
  assert.equal(off.settleMs(p.el({ "data-pk-unsent-settle-ms": "0" })), 0);
  assert.equal(off.settleMs(p.el({ "data-pk-unsent-settle-ms": "junk" })), 3000);
  assert.equal(off.settleMs(p.el({ "data-pk-unsent-settle-ms": "manual" })), -1);
});

test("an edit outside any guard does nothing, offline or not", () => {
  const p = makePage({ onLine: false });
  const input = p.el({});
  off.create(p.window, { backend: null });
  p.fireDoc("input", input);
  assert.equal(p.winListeners.beforeunload, undefined);
  assert.equal(p.html.getAttribute("data-pk-connection"), null);
});

test("an edit while a reconnect is settling still warns if the socket drops again", () => {
  const g = guardedPage();
  g.drop();
  g.p.fireDoc("input", g.input);
  g.back();
  g.p.advance(1000);
  g.p.fireDoc("input", g.input);
  g.p.advance(2000);
  assert.equal(g.guard.hasAttribute("data-pk-unsent"), false, "the settle wait ended");
  g.drop();
  assert.equal(g.guard.hasAttribute("data-pk-unsent"), true);
  assert.equal(g.unload(), true);
});

test("an acknowledgement during the settle wait forgets that edit", () => {
  const g = guardedPage();
  g.drop();
  g.p.fireDoc("input", g.input);
  g.back();
  g.p.advance(1000);
  g.p.fireDoc("input", g.input);
  g.p.fireDoc("pk:unsent-clear", g.input);
  g.p.advance(2000);
  g.drop();
  assert.equal(g.unload(), false);
});

test("an edit made just before the socket is seen dead counts; an older one does not", () => {
  const g = guardedPage();
  g.p.fireDoc("input", g.input);
  g.p.advance(29000);
  g.drop();
  assert.equal(g.guard.hasAttribute("data-pk-unsent"), true, "typed while the dead socket still read connected");

  const old = guardedPage();
  old.p.fireDoc("input", old.input);
  old.p.advance(31000);
  old.drop();
  assert.equal(old.guard.hasAttribute("data-pk-unsent"), false);
});

test("an acknowledged edit is forgotten even if the socket drops immediately", () => {
  const g = guardedPage();
  g.p.fireDoc("input", g.input);
  g.p.fireDoc("pk:unsent-clear", g.input);
  g.drop();
  assert.equal(g.unload(), false);
});

test("navigation drops detached guards and their unload listeners", () => {
  const g = guardedPage();
  g.drop();
  g.p.fireDoc("input", g.input);
  g.guard.isConnected = false;
  g.p.fireWin("phx:page-loading-stop");
  assert.equal(g.p.winListeners.beforeunload.length, 0);
  assert.deepEqual(g.api.unsent.dirty(), []);
});

test("a guarded element LiveView removed no longer holds the page", () => {
  const g = guardedPage();
  g.drop();
  g.p.fireDoc("input", g.input);
  g.guard.isConnected = false;
  assert.equal(g.unload(), false);
});

// ── Store ───────────────────────────────────────────────────────────────────

function storePage(opts) {
  opts = opts || {};
  const p = makePage({ cookie: opts.cookie });
  p.window.localStorage = opts.storage;
  if (opts.user !== null) {
    p.el(Object.assign({
      "data-pk-offline": "",
      "data-pk-offline-user": opts.user || "user-a",
      "data-pk-offline-max-entries": String(opts.maxEntries || 3),
      "data-pk-offline-max-bytes": String(opts.maxBytes || 100),
      "data-pk-offline-max-age-days": "1",
    }));
  }
  let t = 1000;
  const backend = opts.backend === undefined ? memoryBackend() : opts.backend;
  const api = off.create(p.window, { backend, now: () => t });
  return { p, api, backend, tick: (ms) => { t += ms; } };
}

test("readMarker reads the person and the caps", () => {
  const p = makePage();
  assert.equal(off.readMarker(p.document), null);
  p.el({ "data-pk-offline": "", "data-pk-offline-user": "u1", "data-pk-offline-max-entries": "7" });
  assert.deepEqual(off.readMarker(p.document), { user: "u1", maxEntries: 7, maxBytes: 1000000, maxAgeMs: 30 * 86400000, worker: null });
  const q = makePage();
  q.el({ "data-pk-offline": "", "data-pk-offline-user": "u1", "data-pk-offline-sw": "/phoenix_kit/assets/etcher-offline-sw.js" });
  assert.equal(off.readMarker(q.document).worker, "/phoenix_kit/assets/etcher-offline-sw.js", "and the worker it names");
});

test("unavailable without a marker, without IndexedDB, for a bad namespace, or anon without opting in", async () => {
  const cases = [
    storePage({ user: null }).api.store("pub"),
    storePage({ backend: null }).api.store("pub"),
    storePage().api.store(""),
    storePage().api.store("a\u0001b"),
    storePage({ user: "anon" }).api.store("pub"),
  ];
  for (const s of cases) {
    assert.equal(s.available, false);
    assert.deepEqual(await s.list(), []);
    assert.equal(await s.get("k"), null);
    await assert.rejects(s.put("k", 1), (e) => e.reason === "unavailable");
  }
  assert.equal(storePage({ user: "anon" }).api.store("pub", { anonymous: true }).available, true);
});

test("put, get, list in write order, remove, clear", async () => {
  const s = storePage();
  const box = s.api.store("publishing");
  assert.equal(box.available, true);
  assert.equal(box.user, "user-a");
  await box.put("b", { title: "B" });
  s.tick(1);
  await box.put("a", [1, 2]);
  assert.deepEqual((await box.get("b")).value, { title: "B" });
  assert.deepEqual((await box.list()).map((e) => [e.key, e.user, e.namespace]), [["b", "user-a", "publishing"], ["a", "user-a", "publishing"]]);
  assert.equal(await box.remove("b"), true);
  assert.deepEqual((await box.list()).map((e) => e.key), ["a"]);
  assert.equal(await box.clear(), 1);
  assert.deepEqual(await box.list(), []);
});

test("a person reads only their own partition, a namespace only its own", async () => {
  const backend = memoryBackend();
  const a = storePage({ user: "user-a", backend });
  const b = storePage({ user: "user-b", backend });
  await a.api.store("pub").put("k", "from a");
  await a.api.store("other").put("k", "other ns");
  assert.equal(await b.api.store("pub").get("k"), null);
  assert.deepEqual(await b.api.store("pub").list(), []);
  assert.equal(await b.api.store("pub").clear(), 0);
  assert.equal((await a.api.store("pub").get("k")).value, "from a");
  assert.equal((await a.api.store("pub").list()).length, 1);
});

// The memory backend never aborts a transaction. Real IndexedDB fires
// onabort synchronously from abort(), and that error has no .reason — the
// refusal (full, signed out, wiped) has to win.
function fakeIndexedDB() {
  const records = new Map();
  function later(result) {
    const req = { result: undefined, error: null };
    queueMicrotask(() => {
      req.result = result;
      if (req.onsuccess) req.onsuccess({ target: req });
    });
    return req;
  }
  function objectStore() {
    return {
      get(id) { return later(records.has(id) ? records.get(id) : undefined); },
      put(rec) { records.set(rec.id, rec); return later(rec.id); },
      delete(id) { records.delete(id); return later(undefined); },
      index() {
        return {
          getAll(part) {
            return later(Array.from(records.values()).filter((rec) => rec.part === part));
          },
        };
      },
    };
  }
  return {
    records,
    open() {
      const req = { result: null, error: null };
      const db = {
        close() {},
        createObjectStore() { return { createIndex() {} }; },
        transaction() {
          let aborted = false;
          const tx = {
            error: null,
            objectStore,
            abort() {
              aborted = true;
              const err = new Error("AbortError");
              err.name = "AbortError";
              tx.error = err;
              if (tx.onabort) tx.onabort();
            },
          };
          queueMicrotask(() => {
            queueMicrotask(() => {
              if (!aborted && tx.oncomplete) tx.oncomplete();
            });
          });
          return tx;
        },
      };
      queueMicrotask(() => {
        req.result = db;
        if (req.onupgradeneeded) req.onupgradeneeded();
        if (req.onsuccess) req.onsuccess();
      });
      return req;
    },
  };
}

test("an IndexedDB abort keeps the refusal reason", async () => {
  const idb = fakeIndexedDB();
  const p = makePage();
  p.window.indexedDB = idb;
  p.window.localStorage = { getItem: () => null, setItem: noop, removeItem: noop };
  p.el({
    "data-pk-offline": "",
    "data-pk-offline-user": "user-a",
    "data-pk-offline-max-entries": "1",
    "data-pk-offline-max-bytes": "100",
    "data-pk-offline-max-age-days": "1",
  });
  const box = off.create(p.window, { now: () => 1000 }).store("pub");
  await box.put("kept", 1);
  await assert.rejects(box.put("extra", 2), (e) => e && e.reason === "full");
  assert.equal(idb.records.size, 1);
  p.cookies.set("pk_offline_used=; max-age=0");
  await assert.rejects(box.put("kept", 3), (e) => e && e.reason === "signed_out");
  assert.equal(idb.records.size, 1);
});

test("caps: too large, full (replacing a kept key still works), unserialisable", async () => {
  const s = storePage({ maxEntries: 2, maxBytes: 20 });
  const box = s.api.store("pub");
  await assert.rejects(box.put("big", "x".repeat(30)), (e) => e.reason === "too_large");
  await box.put("1", 1);
  await box.put("2", 2);
  await assert.rejects(box.put("3", 3), (e) => e.reason === "full");
  await box.put("2", 22);
  assert.equal((await box.get("2")).value, 22);
  const cyclic = {};
  cyclic.self = cyclic;
  await assert.rejects(box.put("c", cyclic), (e) => e.reason === "invalid");
  await assert.rejects(box.put("u", undefined), (e) => e.reason === "invalid");
});

test("simultaneous writes respect the cap, including across tabs", async () => {
  const a = storePage({ maxEntries: 1 });
  const b = storePage({ maxEntries: 1, backend: a.backend });
  const writes = await Promise.allSettled([a.api.store("pub").put("a", 1), b.api.store("pub").put("b", 2)]);
  assert.equal(writes.filter((w) => w.status === "fulfilled").length, 1);
  assert.equal(writes.find((w) => w.status === "rejected").reason.reason, "full");
  assert.equal(a.backend.m.size, 1);
});

test("reading a single kept entry restores the logout mark", async () => {
  const a = storePage();
  await a.api.store("pub").put("a", 1);
  const b = storePage({ backend: a.backend });
  assert.equal((await b.api.store("pub").get("a")).value, 1);
  assert.ok(off.readCookie(b.p.document, "pk_offline_used"));
});

test("a logout during a pending read prevents returning data or restoring the mark", async () => {
  const a = storePage();
  const box = a.api.store("pub");
  await box.put("a", 1);
  const entry = a.backend.entry.bind(a.backend);
  a.backend.entry = async (...args) => { await Promise.resolve(); return entry(...args); };
  const pending = box.get("a");
  a.p.cookies.set("pk_offline_used=; max-age=0");
  await assert.rejects(pending, (err) => err.reason === "signed_out");
  assert.equal(off.readCookie(a.p.document, "pk_offline_used"), null);
});

test("entries older than the age cap are dropped when read", async () => {
  const s = storePage();
  const box = s.api.store("pub");
  await box.put("old", 1);
  s.tick(86400000 + 1);
  await box.put("new", 2);
  assert.deepEqual((await box.list()).map((e) => e.key), ["new"]);
  assert.equal(s.backend.m.size, 1, "the old one is deleted, not only hidden");
  s.tick(86400000 + 1);
  assert.equal(await box.get("new"), null);
});

test("the first write sets the used cookie the server answers at logout", async () => {
  const s = storePage();
  assert.equal(off.readCookie(s.p.document, "pk_offline_used"), null);
  await s.api.store("pub").put("k", 1);
  const mark = off.readCookie(s.p.document, "pk_offline_used");
  assert.ok(mark && mark.length > 4);
  await s.api.store("pub").put("k2", 1);
  assert.equal(off.readCookie(s.p.document, "pk_offline_used"), mark, "set once, not on every write");
});

test("the used cookie is renewed by every write, and set again by a read that finds entries", async () => {
  // Safari drops a script's cookie after 7 days; without it a logout wipes nothing.
  const s = storePage();
  const written = [];
  const set = s.p.cookies.set;
  s.p.cookies.set = (str) => { written.push(str); set(str); };
  await s.api.store("pub").put("k", 1);
  written.length = 0;
  await s.api.store("pub").put("k", 2);
  assert.ok(written.some((c) => c.startsWith("pk_offline_used=") && c.includes("max-age=31536000")), "renewed");

  s.p.cookies.set("pk_offline_used=; max-age=0");
  // A page loaded after it was dropped, over the same database.
  const later = storePage({ backend: s.backend });
  assert.deepEqual(await later.api.store("empty").list(), []);
  assert.equal(off.readCookie(later.p.document, "pk_offline_used"), null, "nothing kept, nothing said");
  assert.deepEqual((await later.api.store("pub").list()).map((e) => e.value), [2]);
  assert.notEqual(off.readCookie(later.p.document, "pk_offline_used"), null);
});

test("a stale page stays refused after someone else's first write sets a new used mark", async () => {
  const s = storePage();
  const box = s.api.store("pub");
  await box.put("k", 1);
  s.p.cookies.set("pk_offline_used=; max-age=0");
  s.p.cookies.set("pk_offline_used=someone-else");
  await assert.rejects(box.put("k2", 2), (e) => e.reason === "signed_out");
});

test("a page opened before any write adopts the mark another tab of the same person set", async () => {
  const s = storePage();
  const mark = off.ownerTag("user-a") + ".other-tab";
  s.p.cookies.set("pk_offline_used=" + mark);
  const box = s.api.store("pub");
  await box.put("k", 1);
  assert.equal(off.readCookie(s.p.document, "pk_offline_used"), mark);
  assert.equal((await box.list()).length, 1);
});

test("the used mark names its writer: a page opened before any write is refused once another person wrote", async () => {
  const s = storePage({ user: "user-a" });
  const box = s.api.store("pub");
  s.p.cookies.set("pk_offline_used=" + off.ownerTag("user-b") + ".b-tab");
  await assert.rejects(box.put("k", 1), (e) => e.reason === "signed_out");
  await assert.rejects(box.list(), (e) => e.reason === "signed_out");
  await assert.rejects(box.get("k"), (e) => e.reason === "signed_out");
});

test("the first write tags the used mark with its writer", async () => {
  const s = storePage({ user: "user-a" });
  await s.api.store("pub").put("k", 1);
  const mark = off.readCookie(s.p.document, "pk_offline_used");
  assert.equal(mark.split(".")[0], off.ownerTag("user-a"));
  assert.notEqual(off.ownerTag("user-a"), off.ownerTag("user-b"));
});

test("an untagged used mark (an older bundle's) is adopted as before", async () => {
  const s = storePage();
  s.p.cookies.set("pk_offline_used=1700000000000abcdefgh");
  await s.api.store("pub").put("k", 1);
  assert.equal(off.readCookie(s.p.document, "pk_offline_used"), "1700000000000abcdefgh");
});

test("the size cap counts UTF-8 bytes, not characters", async () => {
  const s = storePage({ maxBytes: 20 });
  const box = s.api.store("pub");
  // "\"" + 10 × é + "\"": 12 characters, 22 bytes
  await assert.rejects(box.put("k", "\u00e9".repeat(10)), (e) => e.reason === "too_large");
  // 2 + 6 × é (12 B) + an astral character (4 B) = 18 bytes
  await box.put("k", "\u00e9".repeat(6) + "\u{1F600}");
  assert.equal(off.utf8Length("a\u00e9\u20ac\u{1F600}"), 1 + 2 + 3 + 4);
  // a lone surrogate is one replacement character (3 bytes)
  assert.equal(off.utf8Length("\ud800\u00e9"), 3 + 2);
  assert.equal(off.utf8Length("\ud800"), 3);
});

test("a wipe in progress refuses the store until it is done", async () => {
  const s = storePage();
  const box = s.api.store("pub");
  await box.put("k", 1);
  const done = s.api.wipe();
  await assert.rejects(box.put("k2", 2), (e) => e.reason === "wiped");
  await done;
  assert.equal(s.backend.m.size, 0);
});

test("a wipe with no IndexedDB to delete keeps the wipe cookie", async () => {
  const p = makePage({ cookie: "pk_offline_wipe=1" });
  const api = off.create(p.window, {});
  await api.wipe();
  assert.equal(off.readCookie(p.document, "pk_offline_wipe"), "1");
});

test("a page loaded with the wipe cookie drops the database, then the cookie; nothing opens before", async () => {
  const backend = memoryBackend();
  await backend.put({ id: "x", part: "user-a\u0001pub", user: "user-a", ns: "pub", key: "x", value: "1", at: 1000 });
  const s = storePage({ backend, cookie: "pk_offline_wipe=1" });
  const box = s.api.store("pub");
  const early = [box.put("k", 1), box.list()];
  for (const p of early) await assert.rejects(p, (e) => e.reason === "wiped");
  await new Promise((r) => setImmediate(r));
  assert.equal(backend.dropped, 1);
  assert.equal(backend.m.size, 0);
  assert.equal(off.readCookie(s.p.document, "pk_offline_wipe"), null);
  await box.put("k", 1);
  assert.equal((await box.list()).length, 1);
});

test("a tab opened before the first write still detects a completed wipe in another tab", async () => {
  const values = new Map();
  const storage = { getItem: k => values.get(k) ?? null, setItem: (k, v) => values.set(k, v) };
  const backend = memoryBackend();
  const idle = storePage({ backend, storage }).api.store("pub");
  const active = storePage({ backend, storage }).api;
  await active.store("pub").put("k", 1);
  await active.wipe();
  await assert.rejects(idle.put("late", 2), e => e.reason === "signed_out");
  await storePage({ backend, storage }).api.store("pub").put("new", 3);
});

test("a page whose outbox was used stops writing once a logout elsewhere dropped the used cookie", async () => {
  const s = storePage();
  const box = s.api.store("pub");
  await box.put("k", 1);
  s.p.cookies.set("pk_offline_used=; max-age=0");
  await assert.rejects(box.put("k2", 2), (e) => e.reason === "signed_out");
  await assert.rejects(box.list(), (e) => e.reason === "signed_out");
});

test("readCookie finds a cookie among others", () => {
  assert.equal(off.readCookie({ cookie: "a=1; pk_offline_wipe=1; b=2" }, "pk_offline_wipe"), "1");
  assert.equal(off.readCookie({ cookie: "xpk_offline_wipe=1" }, "pk_offline_wipe"), null);
  assert.equal(off.readCookie({ cookie: "" }, "a"), null);
});

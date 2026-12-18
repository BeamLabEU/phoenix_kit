// Media offline in the page itself: the account menu's "Go offline" item
// (phoenix_kit.js, enabled by a page that offers itself offline) and
// PhoenixKitOfflinePage (phoenix_kit_admin.js), which keeps a Media page
// working when the connection goes: an Offline mark, the pictures opened
// from the viewers kept at download, "needs a connection" for the rest, and
// the drawings sent once the server answers.
//
//   node --test test/js/offline_page.test.cjs

const fs = require("fs");
const path = require("path");
const vm = require("vm");
const assert = require("node:assert");
const { test } = require("node:test");

const ASSETS = path.join(__dirname, "..", "..", "priv", "static", "assets");
const pub = fs.readFileSync(path.join(ASSETS, "phoenix_kit.js"), "utf8");
const admin = fs.readFileSync(path.join(ASSETS, "phoenix_kit_admin.js"), "utf8");

// The source of `function name(...) {...}` in a file.
function fnSource(src, name) {
  const start = src.indexOf("function " + name + "(");
  assert.ok(start !== -1, "no function " + name);
  let i = src.indexOf("{", start), depth = 0;
  for (; i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}" && --depth === 0) break;
  }
  return src.slice(start, i + 1);
}

// ── a small fake DOM ────────────────────────────────────────────────────
function el(tag, attrs) {
  const e = {
    tagName: tag.toUpperCase(), attrs: Object.assign({}, attrs || {}), children: [], parentNode: null,
    style: {}, textContent: "", title: "", disabled: false,
    classes: new Set(),
    get parentElement() { return this.parentNode; },
    get firstElementChild() { return this.children[0] || null; },
    getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; },
    setAttribute(k, v) { this.attrs[k] = String(v); },
    removeAttribute(k) { delete this.attrs[k]; },
    hasAttribute(k) { return k in this.attrs; },
    appendChild(c) { c.parentNode = this; this.children.push(c); return c; },
    removeChild(c) { this.children = this.children.filter((x) => x !== c); c.parentNode = null; return c; },
    contains(o) { for (let n = o; n; n = n.parentNode) if (n === this) return true; return false; },
    closest(sel) { for (let n = this; n; n = n.parentNode) if (n.matches && n.matches(sel)) return n; return null; },
    matches(sel) { return sel.split(",").some((s) => matchOne(this, s.trim())); },
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; },
    querySelectorAll(sel) {
      const out = [];
      (function walk(n) { n.children.forEach((c) => { if (c.matches(sel)) out.push(c); walk(c); }); })(this);
      return out;
    },
    getBoundingClientRect() { return { left: 0, top: 0, width: 0, height: 0 }; },
    addEventListener() {}, blur() {}
  };
  e.classList = {
    add: (c) => e.classes.add(c), remove: (c) => e.classes.delete(c),
    contains: (c) => e.classes.has(c), toggle: (c, on) => (on === undefined ? (e.classes.has(c) ? e.classes.delete(c) : e.classes.add(c)) : on ? e.classes.add(c) : e.classes.delete(c))
  };
  return e;
}
// Enough of CSS selectors for these tests: tag, #id, .class, [attr], [attr="v"], and "a b".
function matchOne(e, sel) {
  const parts = sel.split(/\s+/);
  if (parts.length > 1) {
    if (!matchSimple(e, parts[parts.length - 1])) return false;
    for (let n = e.parentNode; n; n = n.parentNode) if (n.matches && matchOne(n, parts.slice(0, -1).join(" "))) return true;
    return false;
  }
  return matchSimple(e, sel);
}
function matchSimple(e, sel) {
  const re = /([a-zA-Z][\w-]*)|#([\w-]+)|\.([\w-]+)|\[([\w-]+)(?:="([^"]*)")?\]/g;
  let m, any = false;
  while ((m = re.exec(sel))) {
    any = true;
    if (m[1] && e.tagName !== m[1].toUpperCase()) return false;
    if (m[2] && e.attrs.id !== m[2]) return false;
    if (m[3] && !e.classes.has(m[3])) return false;
    if (m[4] && !(m[4] in e.attrs)) return false;
    if (m[4] && m[5] !== undefined && e.attrs[m[4]] !== m[5]) return false;
  }
  return any;
}

// ── the menu item ───────────────────────────────────────────────────────
function menuPage(provider) {
  const body = el("body");
  const li = body.appendChild(el("li", { "data-pk-go-offline": "" }));
  li.classes.add("menu-disabled");
  const btn = li.appendChild(el("button", {
    "data-t-unavailable": "Not available on this page yet",
    "data-t-ready": "Keep this page for use with no connection"
  }));
  btn.disabled = true;
  const hint = btn.appendChild(el("span", { "data-pk-go-offline-hint": "" }));
  hint.textContent = "Not available on this page yet";
  if (provider) body.appendChild(el("span", provider));
  const document = { querySelector: (s) => body.querySelector(s), querySelectorAll: (s) => body.querySelectorAll(s) };
  const run = new Function("document", fnSource(pub, "goOfflineItems") + "; return goOfflineItems;")(document);
  return { li, btn, hint, run };
}

test("Go offline stays greyed out on a page that offers nothing", () => {
  const m = menuPage(null);
  m.run();
  assert.equal(m.btn.disabled, true);
  assert.ok(m.li.classList.contains("menu-disabled"));
  assert.equal(m.hint.textContent, "Not available on this page yet");
});

test("a provider that is not ready (Media at its top level) keeps it greyed out", () => {
  const m = menuPage({ "data-pk-offline-provider": "media-folder", "data-pk-offline-ready": "false" });
  m.run();
  assert.equal(m.btn.disabled, true);
});

test("a ready provider enables it and says what it does", () => {
  const m = menuPage({ "data-pk-offline-provider": "media-folder", "data-pk-offline-ready": "true", "data-pk-offline-folder": "f" });
  m.run();
  assert.equal(m.btn.disabled, false);
  assert.ok(!m.li.classList.contains("menu-disabled"));
  assert.equal(m.btn.getAttribute("aria-disabled"), "false");
  assert.equal(m.hint.textContent, "Keep this page for use with no connection");
});

// ── the page offline ────────────────────────────────────────────────────
const FOLDER = "0190aaaa-0000-7000-8000-000000000001";
const P1 = "0190bbbb-0000-7000-8000-000000000001";
const P2 = "0190bbbb-0000-7000-8000-000000000002";

function driverPage(opts) {
  opts = opts || {};
  const html = el("html");
  const head = html.appendChild(el("head"));
  const body = html.appendChild(el("body"));
  const main = body.appendChild(el("div", { "data-phx-main": "" }));
  main.classes.add("phx-connected");
  main.appendChild(el("span", { "data-pk-offline-provider": "media-folder", "data-pk-offline-folder": opts.folder || FOLDER, "data-pk-offline-ready": "true" }));
  main.appendChild(el("div", { "phx-hook": "MediaOffline", "data-t-needs-connection": "Needs a connection", "data-t-not-kept": "Not kept", "data-t-sending": "Sending %{count}", "data-t-sent": "Sent", "data-folder-badge": "Offline" }));
  const card1 = main.appendChild(el("div", { "phx-click": "click_file", "phx-value-file-uuid": P1 }));
  const card2 = main.appendChild(el("div", { "phx-click": "click_file", "phx-value-file-uuid": P2 }));
  const upload = main.appendChild(el("button", { "phx-click": "open_upload" }));

  const winL = {}, docL = {};
  const saved = [];
  const fetches = [];
  let dirty = opts.dirty || [];
  const connection = { s: "online", watch() { return this.s; }, state() { return this.s; } };
  const Etcher = {
    offline: {
      mounted: [],
      mount(root) { this.mounted.push(root); return Promise.resolve([]); },
      unmount() {},
      dirtyKeys() { return Promise.resolve(dirty.slice()); },
      sync(key, io) {
        return io.fetch().then(() => io.save([{ uuid: "s1" }])).then((ok) => { saved.push(key); if (ok) dirty = dirty.filter((k) => k !== key); return { failed: !ok }; });
      }
    }
  };
  const document = {
    documentElement: html, head, body, activeElement: null,
    createElement: (t) => el(t),
    querySelector: (s) => html.querySelector(s),
    querySelectorAll: (s) => html.querySelectorAll(s),
    addEventListener: (k, f) => { (docL[k] = docL[k] || []).push(f); }
  };
  const window = {
    document,
    innerWidth: 1280,
    navigator: { onLine: true },
    addEventListener: (k, f) => { (winL[k] = winL[k] || []).push(f); },
    dispatchEvent() { return true; },
    PhoenixKitOffline: {
      connection,
      packs: {
        list: () => Promise.resolve([{ id: "media-folder:" + FOLDER, kind: "media_folder", complete: true }]),
        items: () => Promise.resolve([
          { kind: "meta", folders: [FOLDER], shapes_url: "/api/media/offline/files/:uuid/shapes" },
          { kind: "photo", uuid: P1, folder: FOLDER, view: "<div>1</div>" }
        ])
      }
    },
    Etcher
  };
  window.window = window;
  const ctx = vm.createContext({
    window, document, navigator: window.navigator, setTimeout, clearTimeout, Promise, URL, JSON,
    CustomEvent: function (n, o) { this.type = n; this.detail = o && o.detail; this.cancelable = o && o.cancelable; this.defaultPrevented = false; this.preventDefault = () => { this.defaultPrevented = true; }; },
    fetch: (url, init) => { fetches.push({ url, method: (init && init.method) || "GET" }); return Promise.resolve({ ok: true, json: () => Promise.resolve({ shapes: [], saved: true }) }); }
  });
  const start = admin.indexOf("window.PhoenixKitOfflinePage = (function() {");
  const end = admin.indexOf("})();", start) + 5;
  assert.ok(start !== -1, "no PhoenixKitOfflinePage");
  vm.runInContext(admin.slice(start, end), ctx);
  // An element whose innerHTML is a picture's viewer: one child, the root.
  const origCreate = document.createElement;
  document.createElement = (t) => {
    const e = origCreate(t);
    Object.defineProperty(e, "innerHTML", { set(v) { e.children = []; e.appendChild(el("div", { "data-view": v })); } });
    return e;
  };
  const fire = (target, kind) => {
    const ev = { target, stopped: false, prevented: false, key: kind && kind.key,
      preventDefault() { this.prevented = true; }, stopPropagation() { this.stopped = true; }, stopImmediatePropagation() {} };
    (docL[(kind && kind.type) || "click"] || []).forEach((f) => f(ev));
    return ev;
  };
  const emitWin = (k, detail) => {
    const ev = { detail, prevented: false, preventDefault() { this.prevented = true; } };
    (winL[k] || []).forEach((f) => f(ev));
    return ev;
  };
  const tick = () => new Promise((r) => setTimeout(r, 20));
  return { window, html, body, main, card1, card2, upload, connection, Etcher, saved, fetches, fire, emitWin, tick,
    api: window.PhoenixKitOfflinePage, setDirty: (d) => { dirty = d; } };
}

test("online, nothing changes: no mark, clicks go to LiveView", async () => {
  const p = driverPage();
  p.api.start();
  await p.tick();
  assert.ok(!("data-pk-offline-page" in p.html.attrs));
  const ev = p.fire(p.upload);
  assert.equal(ev.stopped, false);
});

test("the connection goes on a kept folder: the Offline mark, and the page answers clicks itself", async () => {
  const p = driverPage();
  p.api.start();
  await p.tick();
  p.connection.s = "reconnecting";
  p.emitWin("pk:connection", { state: "reconnecting" });
  assert.ok("data-pk-offline-page" in p.html.attrs);
  assert.equal(p.body.querySelectorAll("[data-pk-offline-mark]").length, 1);

  // A button that needs the server: stopped, and said so.
  const up = p.fire(p.upload);
  assert.ok(up.stopped && up.prevented);
  assert.equal(p.body.querySelector("[data-pk-offline-toast]").textContent, "Needs a connection");

  // A picture that was not downloaded.
  const two = p.fire(p.card2);
  assert.ok(two.stopped);
  assert.equal(p.body.querySelector("[data-pk-offline-toast]").textContent, "Not kept");

  // A kept picture: its viewer, mounted with Etcher in Annotate.
  const one = p.fire(p.card1);
  assert.ok(one.stopped);
  await p.tick();
  const overlay = p.body.querySelector("[data-pk-offline-viewer]");
  assert.ok(overlay, "the viewer opened");
  assert.equal(overlay.firstElementChild.getAttribute("data-view"), "<div>1</div>");
  assert.equal(p.Etcher.offline.mounted.length, 1);

  // Escape closes it.
  p.fire(p.body, { type: "keydown", key: "Escape" });
  assert.equal(p.body.querySelector("[data-pk-offline-viewer]"), null);
});

test("a folder this device does not keep: nothing happens when the connection goes", async () => {
  const p = driverPage({ folder: "0190cccc-0000-7000-8000-000000000009" });
  p.api.start();
  await p.tick();
  p.connection.s = "offline";
  p.emitWin("pk:connection", { state: "offline" });
  assert.ok(!("data-pk-offline-page" in p.html.attrs));
  assert.equal(p.fire(p.upload).stopped, false);
});

test("back online: the drawings are sent, once, and the mark goes", async () => {
  const p = driverPage();
  p.api.start();
  await p.tick();
  p.connection.s = "offline";
  p.emitWin("pk:connection", { state: "offline" });
  p.setDirty(["file:" + P1]);
  await p.tick();
  assert.equal(p.saved.length, 0, "nothing is sent while offline");

  p.connection.s = "online";
  p.emitWin("pk:connection", { state: "online" });
  await p.tick(); await p.tick();
  assert.ok(!("data-pk-offline-page" in p.html.attrs));
  assert.deepEqual(p.saved, ["file:" + P1]);
  const put = p.fetches.filter((f) => f.method === "PUT");
  assert.equal(put.length, 1);
  assert.equal(put[0].url, "/api/media/offline/files/" + P1 + "/shapes");
  assert.equal(p.body.querySelector("[data-pk-offline-toast]").textContent, "Sent");
});

test("while the page is offline, Etcher's reload on the server's return is cancelled", async () => {
  const p = driverPage();
  p.api.start();
  await p.tick();
  assert.equal(p.emitWin("etcher:server-back").prevented, false, "online, Etcher keeps its own way");
  p.connection.s = "offline";
  p.emitWin("pk:connection", { state: "offline" });
  p.setDirty(["file:" + P1]);
  assert.equal(p.emitWin("etcher:server-back").prevented, true);
  await p.tick();
  assert.equal(p.saved.length, 0, "sent once the page itself is back, not before");
});

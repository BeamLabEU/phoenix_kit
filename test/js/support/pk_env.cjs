"use strict";

// A fake browser page for tests that need the shipped bundles as a browser
// would run them: one `window` shared by every file loaded into it, scripts
// appended to <head> recorded (and made to load or fail on demand), and the
// console captured.
//
//   const env = createEnv({ facts: { admin: { file: "admin-1.js", cdn: null } } });
//   env.load("phoenix_kit.js");           // the public bundle
//   env.load("phoenix_kit_admin.js");     // what a stub's load would run
//
// The older tests build their own stubs and `require` the bundle; this one
// exists for the split, where the same page has to run two files in turn and
// the test has to see what the first one asked the browser to fetch.

const fs = require("fs");
const path = require("path");
const vm = require("vm");

const ASSETS = path.join(__dirname, "..", "..", "..", "priv", "static", "assets");

function createEnv(opts) {
  opts = opts || {};
  const scripts = [];
  const errors = [];
  const warnings = [];
  const logs = [];
  const docListeners = {};
  const winListeners = {};
  const storage = {};
  const els = {};

  function makeEl(tag) {
    const el = {
      tagName: String(tag || "div").toUpperCase(),
      style: {},
      dataset: {},
      attrs: {},
      children: [],
      textContent: "",
      removed: false,
      events: [],
      classList: { add() {}, remove() {}, toggle() {}, contains: () => false },
      setAttribute(k, v) { this.attrs[k] = String(v); },
      getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; },
      removeAttribute(k) { delete this.attrs[k]; },
      hasAttribute(k) { return k in this.attrs; },
      appendChild(c) { this.children.push(c); return c; },
      remove() { this.removed = true; },
      dispatchEvent(e) { this.events.push(e && e.type); },
      addEventListener() {},
      removeEventListener() {},
      querySelector: () => null,
      querySelectorAll: () => [],
      closest: () => null,
      insertAdjacentElement() {},
    };
    return el;
  }

  const marked = { admin: !!opts.adminLayout };
  const document = {
    readyState: opts.readyState || "complete",
    currentScript: null,
    documentElement: makeEl("html"),
    body: makeEl("body"),
    head: {
      appendChild(s) { if (s.tagName === "SCRIPT") scripts.push(s); return s; },
      querySelector: () => null,
    },
    cookie: "",
    createElement: makeEl,
    createElementNS: makeEl,
    createTextNode: (t) => ({ nodeType: 3, textContent: t }),
    getElementById: (id) => els[id] || null,
    // The one selector the bundle asks the document about at load.
    querySelector: (sel) => (sel === "[data-pk-admin]" && marked.admin ? makeEl("div") : null),
    querySelectorAll: () => [],
    addEventListener: (n, fn, capture) => ((docListeners[n] = docListeners[n] || []).push({ fn, capture: !!capture })),
    removeEventListener: (n, fn, capture) => {
      // As in a browser, a listener is removed only with the flag it was added with.
      docListeners[n] = (docListeners[n] || []).filter((l) => !(l.fn === fn && l.capture === !!capture));
    },
  };

  const sessionStorage = {
    getItem: (k) => (k in storage ? storage[k] : null),
    setItem: (k, v) => { storage[k] = String(v); },
    removeItem: (k) => { delete storage[k]; },
  };
  const localStorage = { getItem: () => null, setItem() {}, removeItem() {} };

  function CustomEvent(type, init) { this.type = type; this.detail = init && init.detail; }

  const timers = [];
  let timerIds = 0;

  const sandbox = {
    console: {
      error: (...a) => errors.push(a.join(" ")),
      warn: (...a) => warnings.push(a.join(" ")),
      log: (...a) => logs.push(a.join(" ")),
      debug: () => {},
      info: () => {},
    },
    document,
    sessionStorage,
    localStorage,
    CustomEvent,
    URL,
    // A delay of a second or more is a pause or a retry of the page (the admin
    // bundle's), which a test must not sit through: it waits in `timers` and runs
    // when the test moves the clock past it and calls `env.runTimers()`.
    setTimeout: (fn, ms, ...args) => {
      if (!(ms >= 1000)) return setTimeout(fn, ms, ...args);
      const timer = { id: ++timerIds, at: clock.t + ms, ms, fn, args };
      timers.push(timer);
      return timer.id;
    },
    clearTimeout: (id) => {
      const at = timers.findIndex((t) => t.id === id);
      if (at !== -1) timers.splice(at, 1); else clearTimeout(id);
    },
    setInterval,
    clearInterval,
    requestAnimationFrame: (fn) => setTimeout(fn, 0),
    cancelAnimationFrame: clearTimeout,
    navigator: { userAgent: "node", language: "en" },
    location: { href: "https://app.test/admin", origin: "https://app.test", pathname: "/admin" },
    matchMedia: () => ({ matches: false, addEventListener() {}, removeEventListener() {} }),
    addEventListener: (n, fn, capture) => ((winListeners[n] = winListeners[n] || []).push({ fn, capture: !!capture })),
    removeEventListener: (n, fn, capture) => {
      winListeners[n] = (winListeners[n] || []).filter((l) => !(l.fn === fn && l.capture === !!capture));
    },
    dispatchEvent: (e) => { (winListeners[e.type] || []).slice().forEach((l) => l.fn(e)); return true; },
    MutationObserver: function () { this.observe = () => {}; this.disconnect = () => {}; },
    ResizeObserver: function () { this.observe = () => {}; this.disconnect = () => {}; },
    IntersectionObserver: function () { this.observe = () => {}; this.disconnect = () => {}; },
    getComputedStyle: () => ({ getPropertyValue: () => "" }),
    fetch: () => Promise.reject(new Error("no network in tests")),
    Intl,
  };
  // A clock the test moves: code that asks `Date.now()` sees `env.advance(ms)`,
  // so a pause of seconds is tested without waiting for it.
  const clock = { t: 1_700_000_000_000 };
  const RealDate = Date;
  sandbox.Date = class extends RealDate {
    static now() { return clock.t; }
  };
  sandbox.window = sandbox;
  sandbox.self = sandbox;
  sandbox.globalThis = sandbox;
  sandbox.location.reload = () => {};
  sandbox.history = { replaceState() {}, pushState() {} };
  if (opts.facts) sandbox.PHOENIX_KIT_LIBS = opts.facts;
  if (opts.libBase) sandbox.PHOENIX_KIT_LIB_BASE = opts.libBase;

  const ctx = vm.createContext(sandbox);

  // Runs one shipped file the way a <script> tag would: `currentScript` is
  // set while it evaluates, and CommonJS `module` exists so the pure helpers
  // each file exports for the node tests are returned.
  function load(file, loadOpts) {
    loadOpts = loadOpts || {};
    const full = path.isAbsolute(file) ? file : path.join(ASSETS, file);
    const code = fs.readFileSync(full, "utf8");
    sandbox.module = { exports: {} };
    const src = loadOpts.src || "https://app.test/assets/vendor/" + path.basename(file);
    // `module: true`: as a module runs it (an import, <script
    // type="module">), with no currentScript; the stack names `src`.
    document.currentScript = loadOpts.module ? null : { src, nonce: loadOpts.nonce || "" };
    try {
      vm.runInContext(code, ctx, { filename: loadOpts.module ? src : full });
    } finally {
      document.currentScript = null;
    }
    const exported = sandbox.module.exports;
    delete sandbox.module;
    return exported;
  }

  // The nth script the page asked the browser to fetch settles.
  const settle = (i, ok) => {
    const s = scripts[i];
    if (!s) throw new Error("no script #" + i + " was requested");
    if (ok) s.onload && s.onload(); else s.onerror && s.onerror();
  };

  // The page finished parsing: what DOMContentLoaded listeners were waiting for.
  const fireDocument = (name, ev) => (docListeners[name] || []).slice().forEach((l) => l.fn(ev || { type: name }));

  // Runs the long timers that are due at the clock's time (and any a due one
  // sets that is due as well), oldest first. Returns how many ran.
  const runTimers = () => {
    let ran = 0;
    for (;;) {
      const due = timers.filter((t) => t.at <= clock.t).sort((a, b) => a.at - b.at || a.id - b.id)[0];
      if (!due) return ran;
      timers.splice(timers.indexOf(due), 1);
      due.fn(...due.args);
      ran += 1;
    }
  };

  return {
    advance: (ms) => { clock.t += ms; },
    runTimers,
    // The long timers still waiting: [{ ms, at }].
    pendingTimers: () => timers.map((t) => ({ ms: t.ms, at: t.at })),
    fireDocument,
    // How many listeners the page holds for an event, on the document and on the window.
    listenerCount: (target, name) => ((target === "window" ? winListeners : docListeners)[name] || []).length,
    // Every event name that has at least one listener, mapped to its count.
    listenerCounts: () => ({
      document: Object.fromEntries(Object.entries(docListeners).map(([k, v]) => [k, v.length])),
      window: Object.fromEntries(Object.entries(winListeners).map(([k, v]) => [k, v.length])),
    }),
    markAdminLayout: () => { marked.admin = true; },
    window: sandbox,
    document,
    scripts,
    errors,
    warnings,
    logs,
    els,
    makeEl,
    load,
    loaded: (i) => settle(i, true),
    failed: (i) => settle(i, false),
    storage,
  };
}

// A LiveView `ViewHook` stand-in: callbacks set on it are what the framework
// would call, `handleEvent` registrations and `pushEvent` calls are recorded.
function makeHook(def, el) {
  const h = Object.assign({}, def);
  h.el = el || null;
  h.pushed = [];
  h.handlers = {};
  h.pushEvent = function (name, payload) { h.pushed.push([name, payload]); };
  h.handleEvent = function (name, fn) { h.handlers[name] = fn; };
  return h;
}

module.exports = { createEnv, makeHook, ASSETS };

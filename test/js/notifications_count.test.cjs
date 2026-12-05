"use strict";

// PkNotificationsCount hook in priv/static/assets/phoenix_kit_admin.js: the
// notifications bell's unread count on the account avatar and in the account
// menu, where the admin header hides the bell on phones. It reads the count
// the bell keeps on its root when it mounts and follows the bell's
// `phx:pk-notifications-count` window event after that.
//
// Run: mix test.js  (node --test needs the explicit file on Node 25)

const test = require("node:test");
const assert = require("node:assert/strict");

const noop = () => {};

function stubElement() {
  return {
    style: {},
    dataset: {},
    attrs: {},
    textContent: "",
    classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
    setAttribute(k, v) { this.attrs[k] = String(v); },
    getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; },
    removeAttribute(k) { delete this.attrs[k]; },
    hasAttribute(k) { return k in this.attrs; },
    appendChild: noop,
    remove: noop,
    addEventListener: noop,
    removeEventListener: noop,
    querySelector: () => null,
    querySelectorAll: () => [],
  };
}

// The bell's root, when one is on the page.
let bell = null;

global.document = {
  documentElement: stubElement(),
  head: stubElement(),
  body: stubElement(),
  createElement: stubElement,
  createTextNode: () => ({}),
  getElementById: () => null,
  querySelector: (sel) => (sel === "[data-pk-notifications-unread]" ? bell : null),
  querySelectorAll: () => [],
  addEventListener: noop,
  removeEventListener: noop,
  readyState: "complete",
};

const storage = { getItem: () => null, setItem: noop, removeItem: noop, key: () => null, length: 0 };
const winListeners = {};

global.window = {
  PhoenixKitAdminHooks: {},
  addEventListener: (n, fn) => ((winListeners[n] = winListeners[n] || []).push(fn)),
  removeEventListener: (n, fn) => {
    winListeners[n] = (winListeners[n] || []).filter((l) => l !== fn);
  },
  matchMedia: () => ({ matches: false, addEventListener: noop, removeEventListener: noop }),
  localStorage: storage,
  sessionStorage: storage,
  location: { href: "http://localhost/", reload: noop },
  navigator: { userAgent: "node" },
  document: global.document,
  getComputedStyle: () => ({ display: "block" }),
  setTimeout,
  clearTimeout,
};
global.MutationObserver = class { observe() {} disconnect() {} };
global.localStorage = storage;
global.sessionStorage = storage;

(require("../../priv/static/assets/phoenix_kit.js"), require("../../priv/static/assets/phoenix_kit_admin.js"));
const Hook = global.window.PhoenixKitAdminHooks.PkNotificationsCount;

function bellWith(count) {
  bell = stubElement();
  bell.setAttribute("data-pk-notifications-unread", count);
}

function mount() {
  const el = stubElement();
  el.setAttribute("hidden", "");
  const hook = Object.assign(Object.create(Hook), { el });
  hook.mounted();
  return { hook, el };
}

const push = (count) =>
  (winListeners["phx:pk-notifications-count"] || []).slice().forEach((fn) => fn({ detail: { count } }));

test("on mount it shows the count the bell holds", () => {
  bellWith(3);
  const { hook, el } = mount();
  assert.equal(el.textContent, "3");
  assert.equal(el.hasAttribute("hidden"), false);
  hook.destroyed();
});

test("nothing unread, or no bell at all, leaves it hidden and empty", () => {
  bellWith(0);
  let { hook, el } = mount();
  assert.equal(el.hasAttribute("hidden"), true);
  assert.equal(el.textContent, "");
  hook.destroyed();

  bell = null;
  ({ hook, el } = mount());
  assert.equal(el.hasAttribute("hidden"), true);
  hook.destroyed();
});

test("it follows the bell's pushes, live, both ways", () => {
  bellWith(0);
  const { hook, el } = mount();

  push(1);
  assert.equal(el.textContent, "1");
  assert.equal(el.hasAttribute("hidden"), false);

  push(0);
  assert.equal(el.textContent, "");
  assert.equal(el.hasAttribute("hidden"), true);
  hook.destroyed();
});

test("past 99 it reads 99+, like the bell's badge", () => {
  bellWith(150);
  const { hook, el } = mount();
  assert.equal(el.textContent, "99+");
  push(99);
  assert.equal(el.textContent, "99");
  hook.destroyed();
});

test("a push without a count changes nothing", () => {
  bellWith(2);
  const { hook, el } = mount();
  (winListeners["phx:pk-notifications-count"] || []).forEach((fn) => fn({ detail: {} }));
  assert.equal(el.textContent, "2");
  hook.destroyed();
});

test("once destroyed it stops listening", () => {
  bellWith(2);
  const { hook, el } = mount();
  hook.destroyed();
  push(5);
  assert.equal(el.textContent, "2");
  assert.equal((winListeners["phx:pk-notifications-count"] || []).length, 0);
});

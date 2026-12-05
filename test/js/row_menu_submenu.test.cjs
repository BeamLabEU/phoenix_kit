"use strict";

// Unit tests for the side list of a row menu (`table_row_menu_submenu/1`) in
// priv/static/assets/phoenix_kit_admin.js: the capture-phase click listener on
// its entry, where it opens (right, or left with no room), the keys that move
// in and out of it, and the RowMenu hook closing it with the menu. The real
// listeners and hook run against a small fake DOM.
//
// Run: mix test.js

const test = require("node:test");
const assert = require("node:assert/strict");

const noop = () => {};

// --- a small DOM: attribute selectors only (`[a]`, `[a='v']`, compound, and
// comma lists), which is all the code under test asks for. ----------------

function parseSel(sel) {
  return sel.split(",").map((part) => {
    const conds = [];
    part.trim().replace(/\[([\w-]+)(?:='([^']*)')?\]/g, (_m, name, val) => {
      conds.push([name, val]);
      return "";
    });
    return conds;
  });
}

let focused = null;

class El {
  constructor(attrs = {}, children = []) {
    this.attrs = Object.assign({}, attrs);
    this.children = [];
    this.parentNode = null;
    this.style = {};
    this.disabled = "disabled" in this.attrs;
    this.shown = true;
    this.rect = { top: 100, bottom: 130, left: 300, right: 460 };
    this.offsetWidth = 160;
    this.offsetHeight = 120;
    this.classList = { add: noop, remove: noop, toggle: noop, contains: () => false };
    children.forEach((c) => this.append(c));
  }
  append(c) {
    if (c.parentNode && c.parentNode.children) {
      c.parentNode.children = c.parentNode.children.filter((x) => x !== c);
    }
    c.parentNode = this;
    this.children.push(c);
    return c;
  }
  appendChild(c) {
    return this.append(c);
  }
  replaceChildren(...nodes) {
    this.children.forEach((c) => (c.parentNode = null));
    this.children = [];
    nodes.forEach((n) => this.append(n));
  }
  remove() {
    if (!this.parentNode) return;
    this.parentNode.children = this.parentNode.children.filter((c) => c !== this);
    this.parentNode = null;
  }
  get childNodes() {
    return this.children;
  }
  matches(sel) {
    if (sel === ":popover-open") return false;
    return parseSel(sel).some((conds) =>
      conds.every(([n, v]) => n in this.attrs && (v === undefined || this.attrs[n] === v)),
    );
  }
  closest(sel) {
    for (let el = this; el; el = el.parentNode) if (el.matches && el.matches(sel)) return el;
    return null;
  }
  contains(other) {
    for (let el = other; el; el = el.parentNode) if (el === this) return true;
    return false;
  }
  descendants() {
    return this.children.flatMap((c) => [c, ...c.descendants()]);
  }
  querySelectorAll(sel) {
    return this.descendants().filter((d) => d.matches(sel));
  }
  querySelector(sel) {
    return this.querySelectorAll(sel)[0] || null;
  }
  setAttribute(n, v) {
    this.attrs[n] = String(v);
  }
  getAttribute(n) {
    return n in this.attrs ? this.attrs[n] : null;
  }
  hasAttribute(n) {
    return n in this.attrs;
  }
  removeAttribute(n) {
    delete this.attrs[n];
  }
  addEventListener() {}
  removeEventListener() {}
  getBoundingClientRect() {
    return this.rect;
  }
  // Visible unless it is inside a side list that is not open.
  getClientRects() {
    const list = this.closest("[data-pk-submenu-list]");
    if (list && list !== this) {
      const item = list.closest("[data-pk-submenu]");
      if (!item.hasAttribute("data-open")) return [];
    }
    return this.shown ? [{}] : [];
  }
  focus() {
    focused = this;
    global.document.activeElement = this;
  }
}

const docListeners = {};

global.document = {
  documentElement: new El(),
  head: new El(),
  body: new El(),
  createElement: () => new El(),
  createTextNode: () => ({}),
  getElementById: () => null,
  querySelector: () => null,
  querySelectorAll: () => [],
  addEventListener: (type, fn, opts) => {
    (docListeners[type] = docListeners[type] || []).push({ fn, capture: opts === true });
  },
  removeEventListener: noop,
  readyState: "complete",
  activeElement: null,
};

const storage = { getItem: () => null, setItem: noop, removeItem: noop, key: () => null, length: 0 };

global.window = {
  PhoenixKitAdminHooks: {},
  addEventListener: noop,
  removeEventListener: noop,
  matchMedia: () => ({ matches: false, addEventListener: noop, removeEventListener: noop }),
  localStorage: storage,
  sessionStorage: storage,
  location: { href: "http://localhost/", reload: noop },
  navigator: { userAgent: "node" },
  document: global.document,
  innerWidth: 1000,
  innerHeight: 800,
  setTimeout,
  clearTimeout,
};
global.localStorage = storage;
global.sessionStorage = storage;

require("../../priv/static/assets/phoenix_kit.js");
require("../../priv/static/assets/phoenix_kit_admin.js");
const RowMenu = global.window.PhoenixKitAdminHooks.RowMenu;

// --- fixtures -------------------------------------------------------------

// A row menu: "Edit", then "Change status ›" with three choices, the first
// of which is the current one (focusable, aria-disabled).
function buildSub() {
  const toggle = new El({ role: "menuitem", "data-pk-submenu-toggle": "", "aria-expanded": "false" });
  const published = new El({ role: "menuitemradio", "aria-checked": "true", "aria-disabled": "true" });
  const draft = new El({ role: "menuitemradio", "aria-checked": "false" });
  const list = new El({ role: "menu", "data-pk-submenu-list": "" }, [
    new El({ role: "none" }, [published]),
    new El({ role: "none" }, [draft]),
  ]);
  const sub = new El({ role: "none", "data-pk-submenu": "" }, [toggle, list]);
  return { sub, toggle, list, published, draft };
}

function mountMenu(wrapperAttrs = {}) {
  const edit = new El({ role: "menuitem" });
  const toggle = new El({ role: "menuitem", "data-pk-submenu-toggle": "", "aria-expanded": "false" });
  const published = new El({ role: "menuitemradio", "aria-checked": "true", "aria-disabled": "true" });
  const draft = new El({ role: "menuitemradio", "aria-checked": "false" });
  const archived = new El({ role: "menuitemradio", "aria-checked": "false" });
  const list = new El({ role: "menu", "data-pk-submenu-list": "" }, [
    new El({ role: "none" }, [published]),
    new El({ role: "none" }, [draft]),
    new El({ role: "none" }, [archived]),
  ]);
  const sub = new El({ role: "none", "data-pk-submenu": "" }, [toggle, list]);
  const menu = new El({ "data-row-menu-content": "", role: "menu" }, [
    new El({ role: "none" }, [edit]),
    sub,
  ]);
  const trigger = new El({ "data-row-menu-trigger": "" });
  const wrapper = new El(Object.assign({ "data-row-menu-wrapper": "" }, wrapperAttrs), [trigger, menu]);
  global.document.body.append(wrapper);

  const hook = Object.create(RowMenu);
  hook.el = wrapper;
  hook.mounted();
  return { hook, menu, sub, toggle, list, edit, published, draft, archived, wrapper };
}

function click(target) {
  const e = {
    target,
    stopped: false,
    prevented: false,
    stopPropagation() {
      this.stopped = true;
    },
    stopImmediatePropagation() {
      this.stopped = true;
    },
    preventDefault() {
      this.prevented = true;
    },
  };
  for (const l of docListeners.click || []) {
    if (!l.capture) continue;
    l.fn(e);
    if (e.stopped) break;
  }
  return e;
}

function key(hook, k) {
  const e = {
    key: k,
    prevented: false,
    stopped: false,
    preventDefault() { this.prevented = true; },
    stopPropagation() { this.stopped = true; },
  };
  hook._onKeydown(e);
  return e;
}

// ---------------------------------------------------------------------------

test("one capture-phase click listener for every row menu on the page", () => {
  mountMenu();
  const count = () =>
    ["click", "mouseover", "focusin"].map((t) => (docListeners[t] || []).length).join();
  const before = count();
  mountMenu();
  mountMenu();
  assert.equal(count(), before);
});

test("a press on the entry opens the list, focuses its first item, and goes no further", () => {
  const { sub, toggle, published } = mountMenu();
  const e = click(toggle);
  assert.equal(e.stopped, true, "the row menu's own click (which closes it) never sees the press");
  assert.equal(e.prevented, true);
  assert.ok(sub.hasAttribute("data-open"));
  assert.equal(toggle.getAttribute("aria-expanded"), "true");
  assert.equal(focused, published, "the current choice is reachable (aria-disabled, not disabled)");

  click(toggle);
  assert.ok(!sub.hasAttribute("data-open"), "a second press closes it");
  assert.equal(toggle.getAttribute("aria-expanded"), "false");
});

test("a click on the label inside the entry counts as a press on the entry", () => {
  const { sub, toggle } = mountMenu();
  const span = toggle.append(new El());
  click(span);
  assert.ok(sub.hasAttribute("data-open"));
});

test("a click on a choice is left alone (it runs and closes the menu as usual)", () => {
  const { draft } = mountMenu();
  const e = click(draft);
  assert.equal(e.stopped, false);
  assert.equal(e.prevented, false);
});

test("opens to the right when it fits, to the left when it does not", () => {
  const { sub, toggle } = mountMenu();
  click(toggle);
  assert.ok(!sub.hasAttribute("data-flip"));
  click(toggle);

  sub.rect = { top: 100, bottom: 130, left: 760, right: 920 };
  click(toggle);
  assert.ok(sub.hasAttribute("data-flip"), "920 + 160 is past the 1000px viewport");
  click(toggle);

  // No room on the left either: stays on the right rather than off-screen.
  sub.rect = { top: 100, bottom: 130, left: 100, right: 900 };
  click(toggle);
  assert.ok(!sub.hasAttribute("data-flip"));
});

test("opens upwards when it would run off the bottom", () => {
  const { sub, toggle } = mountMenu();
  sub.rect = { top: 740, bottom: 770, left: 300, right: 460 };
  click(toggle);
  assert.ok(sub.hasAttribute("data-up"));
});

test("hovering the entry places the list before CSS shows it", () => {
  const { sub, toggle } = mountMenu();
  sub.rect = { top: 100, bottom: 130, left: 760, right: 920 };
  docListeners.mouseover.forEach((l) => l.fn({ target: toggle, relatedTarget: null }));
  assert.ok(sub.hasAttribute("data-flip"));
  // The measuring style is put back.
  assert.equal(sub.querySelector("[data-pk-submenu-list]").style.display, undefined);
});

test("→ on the entry opens the list; ← goes back to the entry", () => {
  const { hook, sub, toggle, published } = mountMenu();
  hook.isOpen = true;
  toggle.focus();
  assert.equal(key(hook, "ArrowRight").prevented, true);
  assert.ok(sub.hasAttribute("data-open"));
  assert.equal(focused, published);

  key(hook, "ArrowLeft");
  assert.ok(!sub.hasAttribute("data-open"));
  assert.equal(focused, toggle);
});

test("Esc inside the list closes the list only", () => {
  const { hook, sub, toggle } = mountMenu();
  hook._open();
  click(toggle);
  key(hook, "Escape");
  assert.ok(!sub.hasAttribute("data-open"));
  assert.equal(focused, toggle);
  assert.equal(hook.isOpen, true);
  hook._close();
});

test("arrow keys stay inside the open list and reach the current choice", () => {
  const { hook, toggle, published, draft, archived } = mountMenu();
  hook.isOpen = true;
  click(toggle);
  assert.equal(focused, published);
  key(hook, "ArrowDown");
  assert.equal(focused, draft);
  key(hook, "ArrowDown");
  assert.equal(focused, archived);
  key(hook, "ArrowDown");
  assert.equal(focused, published, "wraps within the list");
});

test("a click on the current (aria-disabled) choice does nothing and keeps the menu open", () => {
  const { hook, published } = mountMenu();
  hook._open();
  const e = click(published);
  assert.equal(e.stopped, true);
  assert.equal(e.prevented, true);
  assert.equal(hook.isOpen, true);
  hook._close();
});

test("Esc or ← leaves the list closed with focus on its entry (focus alone never reopens it)", () => {
  const { hook, sub, toggle } = mountMenu();
  hook._open();
  click(toggle);
  key(hook, "Escape");
  docListeners.focusin.forEach((l) => l.fn({ type: "focusin", target: toggle, relatedTarget: null }));
  assert.ok(!sub.hasAttribute("data-open"));
  assert.equal(toggle.getAttribute("aria-expanded"), "false");
  hook._close();
});

test("focus that Tabs into a list shown by hover marks it open", () => {
  const { sub, draft } = mountMenu();
  docListeners.focusin.forEach((l) => l.fn({ type: "focusin", target: draft, relatedTarget: null }));
  assert.ok(sub.hasAttribute("data-open"));
});

test("opening one side list closes the other", () => {
  const { hook, menu, sub, toggle } = mountMenu();
  const second = buildSub();
  menu.append(second.sub);
  hook._open();
  click(toggle);
  assert.ok(sub.hasAttribute("data-open"));
  click(second.toggle);
  assert.ok(second.sub.hasAttribute("data-open"));
  assert.ok(!sub.hasAttribute("data-open"), "the first closes");
  assert.equal(toggle.getAttribute("aria-expanded"), "false");

  // Hovering the first entry closes the second, which a press left open.
  docListeners.mouseover.forEach((l) => l.fn({ type: "mouseover", target: toggle, relatedTarget: null }));
  assert.ok(!second.sub.hasAttribute("data-open"));
  hook._close();
});

test("a patch while a side list is open keeps it open and focus on the same choice", () => {
  const { hook, wrapper, menu, toggle, draft } = mountMenu();
  hook._open();
  // Portaled out of the row while open (this small DOM keeps it in place).
  global.document.body.append(menu);
  click(toggle);
  key(hook, "ArrowDown");
  assert.equal(focused, draft);

  // The server's copy of the menu, rendered closed.
  const fresh = buildSub();
  const archived = new El({ role: "menuitemradio", "aria-checked": "false" });
  fresh.list.append(new El({ role: "none" }, [archived]));
  const dup = new El({ "data-row-menu-content": "", role: "menu" }, [
    new El({ role: "none" }, [new El({ role: "menuitem" })]),
    fresh.sub,
  ]);
  wrapper.append(dup);
  hook.updated();

  assert.ok(fresh.sub.hasAttribute("data-open"), "the list the user is in stays open");
  assert.equal(fresh.toggle.getAttribute("aria-expanded"), "true");
  assert.equal(focused, fresh.draft, "a menuitemradio gets its focus back");
  hook._close();
});

test("right-to-left: ← opens the list, → goes back, and it opens on the left", () => {
  const { hook, sub, toggle, published } = mountMenu({ dir: "rtl" });
  hook.isOpen = true;
  toggle.focus();
  assert.equal(key(hook, "ArrowRight").prevented, false, "→ is not 'in' on an RTL page");
  assert.ok(!sub.hasAttribute("data-open"));
  key(hook, "ArrowLeft");
  assert.ok(sub.hasAttribute("data-open"));
  assert.equal(focused, published);
  assert.ok(!sub.hasAttribute("data-flip"), "room on the left: the natural side");
  key(hook, "ArrowRight");
  assert.ok(!sub.hasAttribute("data-open"));
  assert.equal(focused, toggle);

  // No room on the left: flips to the right.
  sub.rect = { top: 100, bottom: 130, left: 40, right: 200 };
  key(hook, "ArrowLeft");
  assert.ok(sub.hasAttribute("data-flip"));
});

test("arrow keys in the menu itself skip the side list's items", () => {
  const { hook, edit, toggle } = mountMenu();
  hook.isOpen = true;
  edit.focus();
  key(hook, "ArrowDown");
  assert.equal(focused, toggle);
  key(hook, "ArrowDown");
  assert.equal(focused, edit);
});

test("closing the row menu closes its side list", () => {
  const { hook, sub, toggle } = mountMenu();
  hook._open();
  click(toggle);
  assert.ok(sub.hasAttribute("data-open"));
  hook._close();
  assert.ok(!sub.hasAttribute("data-open"));
  assert.equal(toggle.getAttribute("aria-expanded"), "false");
});

test("opening a menu whose first item is a disabled choice focuses the first enabled one", () => {
  const current = new El({ role: "menuitemradio", "aria-checked": "true", disabled: "" });
  const other = new El({ role: "menuitemradio", "aria-checked": "false" });
  const menu = new El({ "data-row-menu-content": "", role: "menu" }, [
    new El({ role: "none" }, [current]),
    new El({ role: "none" }, [other]),
  ]);
  const wrapper = new El({ "data-row-menu-wrapper": "" }, [new El({ "data-row-menu-trigger": "" }), menu]);
  global.document.body.append(wrapper);
  const hook = Object.create(RowMenu);
  hook.el = wrapper;
  hook.mounted();
  hook._open();
  assert.equal(focused, other);
  hook._close();
});

test("Escape on the menu or its side list prevents default and stops propagation", () => {
  const { hook, sub, toggle } = mountMenu();
  hook._open();
  click(toggle);

  // Inside the side list: closes only the list and does not leak Escape to a
  // surrounding <dialog> or phx-window-keydown handler.
  const subEsc = key(hook, "Escape");
  assert.equal(subEsc.prevented, true);
  assert.equal(subEsc.stopped, true);
  assert.ok(!sub.hasAttribute("data-open"));
  assert.equal(hook.isOpen, true);

  // On the menu itself: closes the menu and still consumes Escape.
  const menuEsc = key(hook, "Escape");
  assert.equal(menuEsc.prevented, true);
  assert.equal(menuEsc.stopped, true);
  assert.equal(hook.isOpen, false);
});

test("a patch while a side list is hovered keeps its flip and up placement", () => {
  const { hook, wrapper, menu, sub } = mountMenu();
  hook._open();
  global.document.body.append(menu);
  // Placed by hover (not clicked open): data-flip and data-up, no data-open.
  sub.setAttribute("data-flip", "");
  sub.setAttribute("data-up", "");

  const fresh = buildSub();
  const dup = new El({ "data-row-menu-content": "", role: "menu" }, [
    new El({ role: "none" }, [new El({ role: "menuitem" })]),
    fresh.sub,
  ]);
  wrapper.append(dup);
  hook.updated();

  assert.ok(!fresh.sub.hasAttribute("data-open"), "stays hover-only, not forced open");
  assert.ok(fresh.sub.hasAttribute("data-flip"), "flip placement survives the patch");
  assert.ok(fresh.sub.hasAttribute("data-up"), "upward placement survives the patch");
  hook._close();
});

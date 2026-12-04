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
    c.parentNode = this;
    this.children.push(c);
    return c;
  }
  appendChild(c) {
    return this.append(c);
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
// of which is the current one (disabled).
function mountMenu() {
  const edit = new El({ role: "menuitem" });
  const toggle = new El({ role: "menuitem", "data-pk-submenu-toggle": "", "aria-expanded": "false" });
  const published = new El({ role: "menuitemradio", "aria-checked": "true", disabled: "" });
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
  const wrapper = new El({ "data-row-menu-wrapper": "" }, [trigger, menu]);
  global.document.body.append(wrapper);

  const hook = Object.create(RowMenu);
  hook.el = wrapper;
  hook.mounted();
  return { hook, menu, sub, toggle, list, edit, published, draft, archived };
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
  const e = { key: k, prevented: false, preventDefault() { this.prevented = true; } };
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

test("a press on the entry opens the list, focuses its first enabled item, and goes no further", () => {
  const { sub, toggle, draft } = mountMenu();
  const e = click(toggle);
  assert.equal(e.stopped, true, "the row menu's own click (which closes it) never sees the press");
  assert.equal(e.prevented, true);
  assert.ok(sub.hasAttribute("data-open"));
  assert.equal(toggle.getAttribute("aria-expanded"), "true");
  assert.equal(focused, draft, "the current (disabled) choice is skipped");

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
  const { hook, sub, toggle, draft } = mountMenu();
  hook.isOpen = true;
  toggle.focus();
  assert.equal(key(hook, "ArrowRight").prevented, true);
  assert.ok(sub.hasAttribute("data-open"));
  assert.equal(focused, draft);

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

test("arrow keys stay inside the open list and skip the current choice", () => {
  const { hook, toggle, draft, archived } = mountMenu();
  hook.isOpen = true;
  click(toggle);
  assert.equal(focused, draft);
  key(hook, "ArrowDown");
  assert.equal(focused, archived);
  key(hook, "ArrowDown");
  assert.equal(focused, draft, "wraps within the list");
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

"use strict";

// The admin SortableGrid hook (`<.draggable_list>`): keyboard moves, form mode
// (the order in hidden inputs that move with their items) and the touch-hold
// delay handed to SortableJS. A tiny fake DOM stands in for the list.
//
//   node --test test/js/sortable_grid_moves.test.cjs

const test = require("node:test");
const assert = require("node:assert/strict");
const { createEnv, makeHook } = require("./support/pk_env.cjs");

class Node {
  constructor(classes, dataset) {
    this.children = [];
    this.parentElement = null;
    this.dataset = Object.assign({}, dataset || {});
    this._classes = new Set(classes || []);
    this.classList = { contains: (c) => this._classes.has(c), add: (c) => this._classes.add(c) };
    this.listeners = {};
    this.events = [];
    this.focused = false;
  }
  append(child) {
    child.parentElement = this;
    this.children.push(child);
    return child;
  }
  _move(other, offset) {
    const list = this.parentElement.children;
    list.splice(list.indexOf(other), 1);
    list.splice(list.indexOf(this) + offset, 0, other);
    other.parentElement = this.parentElement;
  }
  after(other) { this._move(other, 1); }
  before(other) { this._move(other, 0); }
  focus() { this.focused = true; }
  addEventListener(name, fn) { this.listeners[name] = fn; }
  removeEventListener(name) { delete this.listeners[name]; }
  dispatchEvent(e) { this.events.push(e.type); }
  appendChild(child) {
    this.children.push(child);
    return child;
  }
  // The item's own hidden order input, a direct child.
  get input() { return this.children.find((c) => c.tagName === "INPUT") || null; }
  querySelector() { return null; }
  querySelectorAll(sel) {
    if (sel !== ".sortable-item[data-id]") return [];
    const found = [];
    const walk = (node) => {
      for (const c of node.children || []) {
        if (c.classList && c.classList.contains("sortable-item") && c.dataset && c.dataset.id !== undefined) {
          found.push(c);
        }
        walk(c);
      }
    };
    walk(this);
    return found;
  }
}

function list(ids, dataset) {
  const el = new Node([], Object.assign({ sortableKeyboard: "true" }, dataset || {}));
  ids.forEach((id) => {
    const item = el.append(new Node(["sortable-item"], { id }));
    item.children.push({
      tagName: "INPUT",
      name: "order[]",
      hasAttribute: (a) => a === "data-sortable-order",
      dispatchEvent(e) { item.events.push("input:" + e.type); },
    });
  });
  return el;
}

function setup(el, sortableOpts) {
  const env = createEnv();
  env.load("phoenix_kit.js");
  env.window.Event = function (type, init) { this.type = type; this.bubbles = !!(init && init.bubbles); };
  env.window.PhoenixKitInternals.loadVendored = () => {
    env.window.Sortable = {
      create(_el, opts) {
        if (sortableOpts) Object.assign(sortableOpts, opts);
        return { destroy() {} };
      },
    };
    return Promise.resolve();
  };
  env.load("phoenix_kit_admin.js");
  const hook = makeHook(env.window.PhoenixKitAdminHooks.SortableGrid, el);
  hook.pushEventTo = (target, name, payload) => hook.pushed.push([target + " " + name, payload]);
  hook.env = env;
  return hook;
}

// Objects made inside the vm are of another realm: compare their JSON.
const plain = (v) => JSON.parse(JSON.stringify(v));
const ids = (el) => el.children.map((c) => c.dataset.id);
const key = (target, k, extra) =>
  Object.assign({ key: k, target, defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } }, extra || {});

test("keyTarget: one place either way, or to an end", () => {
  const h = setup(list([]));
  assert.equal(h.keyTarget("ArrowUp", 2, 4), 1);
  assert.equal(h.keyTarget("ArrowLeft", 2, 4), 1);
  assert.equal(h.keyTarget("ArrowDown", 2, 4), 3);
  assert.equal(h.keyTarget("ArrowRight", 2, 4), 3);
  assert.equal(h.keyTarget("Home", 2, 4), 0);
  assert.equal(h.keyTarget("End", 2, 4), 4);
  assert.equal(h.keyTarget("a", 2, 4), undefined);
});

test("an arrow key moves the focused item and sends the order like a drop", () => {
  const el = list(["a", "b", "c"], { sortableEvent: "reorder" });
  const h = setup(el);
  h.mounted();

  const b = el.children[1];
  const ev = key(b, "ArrowDown");
  el.listeners.keydown(ev);

  assert.deepEqual(ids(el), ["a", "c", "b"]);
  assert.ok(ev.defaultPrevented);
  assert.ok(b.focused);
  assert.deepEqual(plain(h.pushed), [["reorder", { ordered_ids: ["a", "c", "b"], moved_id: "b" }]]);
});

test("Home and End move to either end; a move past an end does nothing", () => {
  const el = list(["a", "b", "c"], { sortableEvent: "reorder" });
  const h = setup(el);
  h.mounted();

  el.listeners.keydown(key(el.children[2], "Home"));
  assert.deepEqual(ids(el), ["c", "a", "b"]);
  el.listeners.keydown(key(el.children[0], "End"));
  assert.deepEqual(ids(el), ["a", "b", "c"]);

  const ev = key(el.children[0], "ArrowUp");
  el.listeners.keydown(ev);
  assert.deepEqual(ids(el), ["a", "b", "c"]);
  assert.ok(ev.defaultPrevented, "the page does not scroll either");
  assert.equal(h.pushed.length, 2);
});

test("keys inside an item's own controls, with a modifier, or with keyboard off are left alone", () => {
  const el = list(["a", "b"], { sortableEvent: "reorder" });
  const h = setup(el);
  h.mounted();

  const inner = new Node([], {});
  inner.parentElement = el.children[0];
  el.listeners.keydown(key(inner, "ArrowDown"));
  el.listeners.keydown(key(el.children[0], "ArrowDown", { altKey: true }));
  assert.deepEqual(ids(el), ["a", "b"]);

  delete el.dataset.sortableKeyboard;
  el.listeners.keydown(key(el.children[0], "ArrowDown"));
  assert.deepEqual(ids(el), ["a", "b"]);
  assert.deepEqual(h.pushed, []);
});

test("a held key autorepeats nothing: one press, one place", () => {
  const el = list(["a", "b", "c"], { sortableEvent: "reorder" });
  const h = setup(el);
  h.mounted();

  const ev = key(el.children[0], "ArrowDown", { repeat: true });
  el.listeners.keydown(ev);

  assert.deepEqual(ids(el), ["a", "b", "c"]);
  assert.ok(ev.defaultPrevented, "a repeat does not scroll the page either");
  assert.deepEqual(h.pushed, []);
});

test("form mode: the moved item's input fires input and no event is pushed", () => {
  const el = list(["a", "b"], { sortableInput: "order[]" });
  const h = setup(el);
  h.mounted();

  el.listeners.keydown(key(el.children[0], "ArrowDown"));

  assert.deepEqual(ids(el), ["b", "a"]);
  assert.deepEqual(el.children[1].events, ["input:input"]);
  assert.deepEqual(h.pushed, []);
});

test("a drop into another form-mode list renames its input and keeps both scopes", () => {
  const from = list(["a"], { sortableInput: "left[]", sortableScopeGroupUuid: "g1", sortableEvent: "moved" });
  const to = list(["b"], { sortableInput: "right[]", sortableScopeGroupUuid: "g2" });
  const h = setup(from);
  const item = from.children[0];
  to.append(item);
  // The drop moved the node: it is in the destination's children only.
  from.children.splice(0, 1);

  h.reordered(from, to, item);

  assert.equal(item.input.name, "right[]");
  assert.deepEqual(item.events, ["input:input"]);
  assert.deepEqual(plain(h.pushed), [
    ["moved", { ordered_ids: ["b", "a"], moved_id: "a", groupUuid: "g2", fromGroupUuid: "g1" }],
  ]);
});

test("a drop into another form-mode list also tells the form it came from", () => {
  // The source list keeps an item, so its form can hear of the loss through
  // the input that stayed behind. Without that event the source's LiveView
  // still holds the item and its next render puts it back beside the
  // destination's copy, posting under both input names.
  const from = list(["a", "c"], { sortableInput: "left[]" });
  const to = list(["b"], { sortableInput: "right[]" });
  const h = setup(from);
  const item = from.children[0];
  const stayed = from.children[1];
  to.append(item);
  from.children.splice(0, 1);

  h.reordered(from, to, item);

  assert.equal(item.input.name, "right[]");
  assert.deepEqual(item.events, ["input:input"]);
  assert.deepEqual(stayed.events, ["input:input"]);
});

test("an item from an event list dropped into a form list gets an input", () => {
  const from = list(["a"], { sortableEvent: "moved" });
  const to = list(["b"], { sortableInput: "right[]" });
  const item = from.children[0];
  item.children = [];
  const h = setup(from);
  const make = h.env.document.createElement;
  h.env.document.createElement = (tag) => {
    const el = make(tag);
    el.events = [];
    el.dispatchEvent = (e) => el.events.push(e.type);
    return el;
  };
  to.append(item);

  h.reordered(from, to, item);

  assert.equal(item.input.name, "right[]");
  assert.deepEqual(item.input.events, ["input"]);
  assert.equal(item.input.value, "a");
  assert.equal(item.input.type, "hidden");
  assert.equal(item.input.getAttribute("data-sortable-order"), "");
});

test("an item leaving a form list for an event list drops its input and tells the form", () => {
  const from = list(["a", "c"], { sortableInput: "left[]" });
  const to = list(["b"], { sortableEvent: "moved" });
  const item = from.children[0];
  const input = item.input;
  let removed = false;
  input.remove = () => { removed = true; };
  const stayed = from.children[1];
  const h = setup(from);
  to.append(item);
  from.children.splice(0, 1);

  h.reordered(from, to, item);

  assert.equal(removed, true);
  assert.deepEqual(stayed.events, ["input:input"]);
  assert.deepEqual(plain(h.pushed), [["moved", { ordered_ids: ["b", "a"], moved_id: "a" }]]);
});

test("an input of a list nested in the item is not the item's", () => {
  const from = list(["a"], { sortableEvent: "moved" });
  const to = list(["b"], { sortableEvent: "moved" });
  const item = from.children[0];
  item.children = [];
  const nested = new Node(["sortable-item"], { id: "x" });
  let removed = false;
  nested.children.push({ tagName: "INPUT", hasAttribute: () => true, remove() { removed = true; } });
  item.append(new Node([], {})).append(nested);
  const h = setup(from);
  to.append(item);
  from.children.splice(0, 1);

  h.reordered(from, to, item);

  assert.equal(removed, false);
});

test("a target routes the event to the LiveComponent", () => {
  const el = list(["a", "b"], { sortableEvent: "reorder", sortableTarget: "#comp" });
  const h = setup(el);
  h.reordered(el, el, el.children[0]);
  assert.equal(h.pushed[0][0], "#comp reorder");
});

test("touch delay goes to SortableJS for touch only; without it nothing is set", async () => {
  const opts = {};
  const el = list(["a"], { sortableTouchDelay: "250" });
  el.querySelectorAll = () => [];
  setup(el, opts).mounted();
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(opts.delay, 250);
  assert.equal(opts.delayOnTouchOnly, true);

  const plain = {};
  const el2 = list(["a"]);
  el2.querySelectorAll = () => [];
  setup(el2, plain).mounted();
  await new Promise((r) => setTimeout(r, 150));
  assert.equal(plain.delay, undefined);
  assert.equal(typeof plain.onEnd, "function");
});

test("nested sortable lists do not leak child ids into the outer list's ordered_ids", () => {
  const outer = list(["a", "b"], { sortableEvent: "reorder" });
  const nested = list(["n1", "n2"], { sortableEvent: "reorder_nested" });
  outer.children[0].append(nested);
  const h = setup(outer);

  h.reordered(outer, outer, outer.children[0]);

  assert.deepEqual(plain(h.pushed), [
    ["reorder", { ordered_ids: ["a", "b"], moved_id: "a" }],
  ]);
});

test("emptying a form-mode list posts a blank value for the list that was left", () => {
  const from = list(["a"], { sortableInput: "left[]" });
  const to = list(["b"], { sortableInput: "right[]" });
  const h = setup(from);
  const item = from.children[0];
  to.append(item);
  from.children.splice(0, 1);

  h.reordered(from, to, item);

  const blank = from.children.find((c) => c.tagName === "INPUT");
  assert.equal(blank.name, "left[]");
  assert.equal(blank.value, "");
  assert.equal(blank.attrs["data-sortable-blank"], "");
  assert.deepEqual(item.events, ["input:input"]);
});

test("emptying a form-mode list into another form tells the source form", () => {
  const from = list(["a"], { sortableInput: "left[]" });
  const to = list([], { sortableInput: "right[]" });
  const otherForm = {};
  const h = setup(from);
  const item = from.children[0];
  item.input.form = otherForm;
  to.append(item);
  from.children.splice(0, 1);

  h.reordered(from, to, item);

  const blank = from.children.find((c) => c.tagName === "INPUT");
  assert.equal(blank.name, "left[]");
  assert.deepEqual(blank.events, ["input"]);
});

test("emptying a form-mode list into a list outside any form tells the source form", () => {
  const from = list(["a"], { sortableInput: "left[]" });
  const to = list([], { sortableInput: "right[]" });
  const h = setup(from);
  const item = from.children[0];
  // The destination is in no form; the blank the source gets is in the source's.
  item.input.form = null;
  const created = [];
  const make = h.env.window.document.createElement;
  h.env.window.document.createElement = function (tag) {
    const el = make.call(this, tag);
    el.form = { name: "source" };
    created.push(el);
    return el;
  };
  to.append(item);
  from.children.splice(0, 1);

  h.reordered(from, to, item);

  assert.equal(created.length, 1);
  assert.deepEqual(created[0].events, ["input"]);
});

test("a list that takes an item drops the blank value it posted while empty", () => {
  const from = list(["a", "c"], { sortableInput: "left[]" });
  const to = list([], { sortableInput: "right[]" });
  const blank = {
    tagName: "INPUT",
    name: "right[]",
    value: "",
    removed: false,
    classList: { contains: () => false },
    hasAttribute: (a) => a === "data-sortable-blank",
    remove() { this.removed = true; },
  };
  to.children.push(blank);
  const h = setup(from);
  const item = from.children[0];
  to.append(item);
  from.children.splice(0, 1);

  h.reordered(from, to, item);

  assert.equal(blank.removed, true);
  assert.equal(item.input.name, "right[]");
  // The source still has an item, so it gets no blank of its own.
  assert.equal(from.children.some((c) => c.tagName === "INPUT"), false);
});

test("a move inside one list leaves a blank input alone", () => {
  const el = list(["a", "b"], { sortableInput: "order[]" });
  const blank = {
    tagName: "INPUT",
    removed: false,
    classList: { contains: () => false },
    hasAttribute: (a) => a === "data-sortable-blank",
    remove() { this.removed = true; },
  };
  el.children.push(blank);
  const h = setup(el);

  h.reordered(el, el, el.children[0]);

  assert.equal(blank.removed, false);
});

test("two form-mode lists in the same form fire one input event on a cross-list move", () => {
  const sharedForm = {};
  const from = list(["a", "c"], { sortableInput: "left[]" });
  const to = list(["b"], { sortableInput: "right[]" });
  from.children.forEach((c) => { c.input.form = sharedForm; });
  to.children.forEach((c) => { c.input.form = sharedForm; });

  const h = setup(from);
  const item = from.children[0];
  const stayed = from.children[1];
  to.append(item);
  from.children.splice(0, 1);

  h.reordered(from, to, item);

  assert.deepEqual(item.events, ["input:input"]);
  assert.deepEqual(stayed.events, []);
});

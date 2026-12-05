"use strict";

// Unit tests for PkDialog's `data-close-guard="ask"` in
// priv/static/assets/phoenix_kit.js: an Escape or backdrop click on a dialog
// that holds unsaved data is refused and opens the question dialog the
// component rendered next to it (`#<id>-close-ask`); the question's answers
// come back as DOM events dispatched on the guarded dialog. Escape is caught
// on keydown, because a `cancel` event cannot always be refused. Also `data-unsaved` (the server's word that there
// is unsaved data) and `data-close-js` (a dialog whose close runs LiveView.JS
// commands instead of pushing an event).
//
// Run: mix test.js  (node --test needs the explicit file on Node 25)

const test = require("node:test");
const assert = require("node:assert/strict");

const noop = () => {};

function stubElement() {
  return {
    style: {},
    dataset: {},
    classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
    setAttribute: noop,
    getAttribute: () => null,
    removeAttribute: noop,
    appendChild: noop,
    remove: noop,
    addEventListener: noop,
    removeEventListener: noop,
    querySelector: () => null,
    querySelectorAll: () => [],
  };
}

const byId = {};
// Listeners the bundle puts on the document, so a test can fire at them.
let docListeners = {};
const docFire = (name, event) => (docListeners[name] || []).slice().forEach((fn) => fn(event));

global.document = {
  documentElement: stubElement(),
  head: stubElement(),
  body: stubElement(),
  createElement: stubElement,
  createTextNode: () => ({}),
  getElementById: (id) => byId[id] || null,
  querySelector: () => null,
  querySelectorAll: (selector) => (selector === "dialog" ? Object.values(byId) : []),
  addEventListener: (name, fn) => { (docListeners[name] = docListeners[name] || []).push(fn); },
  removeEventListener: (name, fn) => { docListeners[name] = (docListeners[name] || []).filter((f) => f !== fn); },
  readyState: "complete",
};

const storage = {
  getItem: () => null,
  setItem: noop,
  removeItem: noop,
  key: () => null,
  length: 0,
};

global.window = {
  PhoenixKitHooks: {},
  addEventListener: noop,
  removeEventListener: noop,
  matchMedia: () => ({ matches: false, addEventListener: noop, removeEventListener: noop }),
  localStorage: storage,
  sessionStorage: storage,
  location: { href: "http://localhost/", reload: noop },
  navigator: { userAgent: "node" },
  document: global.document,
  setTimeout,
  clearTimeout,
};

global.localStorage = storage;
global.sessionStorage = storage;

const { holdsUnsaved, pushDialogClose, askInput, byPerson } = require("../../priv/static/assets/phoenix_kit.js");
const PkDialog = global.window.PhoenixKitHooks.PkDialog;

// A <dialog> stub with the listeners a hook adds, so events can be fired at it.
function dialog(id, dataset) {
  const listeners = {};
  const el = {
    id: id,
    dataset: Object.assign({}, dataset),
    modal: false,
    open: false,
    children: [],
    closes: 0,
    animations: 0,
    matches: (selector) => (selector === ":modal" ? el.modal : false),
    setAttribute: (name) => { if (name === "open") el.open = true; },
    showModal: () => { el.modal = true; el.open = true; },
    close: () => {
      if (!el.open) return;
      el.modal = false;
      el.open = false;
      el.closes += 1;
      (listeners.close || []).forEach((fn) => fn({ target: el }));
    },
    popover: false,
    list: false,
    contains: (other) => other === el,
    querySelector: (selector) => {
      if (selector === ".modal-box") return { animate: () => { el.animations += 1; } };
      if (selector === ":popover-open") return el.popover ? {} : null;
      return null;
    },
    // `list`: "open" = a bound element on screen, "hidden" = bound but not shown.
    querySelectorAll: (selector) => {
      if (selector === "dialog, [popover]") return el.children.slice();
      if (selector.indexOf("phx-window-keydown") === -1 || !el.list) return [];
      return [{ getClientRects: () => (el.list === "hidden" ? [] : [{}]) }];
    },
    addEventListener: (name, fn) => { (listeners[name] = listeners[name] || []).push(fn); },
    removeEventListener: noop,
    fire: (name, event) => (listeners[name] || []).forEach((fn) => fn(event)),
  };
  byId[id] = el;
  return el;
}

// A guarded dialog with its question next to it, and a mounted hook on it.
function guarded(dataset, { withQuestion = true } = {}) {
  Object.keys(byId).forEach((k) => delete byId[k]);
  docListeners = { keydown: [] };
  const el = dialog("plan", Object.assign({ show: "true", closeEvent: "close_plan" }, dataset));
  const ask = dialog("plan-close-ask", { show: "false", closeJs: "[[\"dispatch\"]]" });
  if (!withQuestion) delete byId["plan-close-ask"];
  const pushed = [];
  const hook = Object.create(PkDialog);
  hook.el = el;
  hook.pushEvent = (event, payload) => pushed.push([event, payload]);
  hook.pushEventTo = (cid, event, payload) => pushed.push([event, payload, cid]);
  hook.handleEvent = noop;
  hook.mounted();
  return { el, ask, hook, pushed };
}

const answer = (target) => ({ target: target });

// An Escape keydown from a field of `owner` (what `closest("dialog")` finds).
function escape(owner, more) {
  const e = Object.assign(
    { key: "Escape", isComposing: false, defaultPrevented: false, prevented: 0, stopped: 0,
      target: { closest: (sel) => (sel === "dialog" ? owner : null) } },
    more
  );
  e.preventDefault = () => { e.prevented += 1; e.defaultPrevented = true; };
  e.stopPropagation = () => { e.stopped += 1; };
  return e;
}

test("unsaved data is a typed-into form or the server's word", () => {
  assert.equal(holdsUnsaved(null), false);
  assert.equal(holdsUnsaved({ dataset: {} }), false);
  assert.equal(holdsUnsaved({ _pkTouched: true, dataset: {} }), true);
  assert.equal(holdsUnsaved({ dataset: { unsaved: "true" } }), true);
  assert.equal(holdsUnsaved({ dataset: { unsaved: "false" } }), false);
});

test("a clean dialog closes at once: no question, no nudge", () => {
  const { el, ask, hook } = guarded({ closeGuard: "ask" });
  assert.equal(hook._refuseUnsaved(), false);
  assert.equal(ask.modal, false);
  assert.equal(el.animations, 0);
});

test("an attempt on unsaved data is refused, nudges the box and opens the question", () => {
  const { el, ask, hook, pushed } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  assert.equal(hook._refuseUnsaved(), true);
  assert.equal(ask.modal, true);
  assert.equal(el.animations, 1);
  // A second attempt while the question is up neither closes nor nudges again.
  assert.equal(hook._refuseUnsaved(), true);
  assert.equal(el.animations, 1);
  assert.deepEqual(pushed, []);
});

test("the server's word alone asks too", () => {
  const { ask, hook } = guarded({ closeGuard: "ask", unsaved: "true" });
  assert.equal(hook._refuseUnsaved(), true);
  assert.equal(ask.modal, true);
});

test("'stay' closes the question and keeps the dialog; the next attempt asks again", () => {
  const { el, ask, hook, pushed } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  hook._refuseUnsaved();
  el.fire("pk:close-ask-stay", answer(el));
  assert.equal(ask.modal, false);
  assert.equal(el.modal, true);
  assert.equal(el._pkTouched, true);
  assert.deepEqual(pushed, []);
  // The key press that answered must not ask again; a later attempt does.
  assert.equal(hook._refuseUnsaved(), true);
  assert.equal(ask.modal, false);
  el._pkAskAnsweredAt = Date.now() - 1000;
  assert.equal(hook._refuseUnsaved(), true);
  assert.equal(ask.modal, true);
});

test("'leave' closes both and pushes the dialog's close event once", () => {
  const { el, ask, hook, pushed } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  hook._refuseUnsaved();
  el.fire("pk:close-ask-leave", answer(el));
  assert.equal(ask.modal, false);
  assert.equal(el.modal, false);
  assert.equal(el._pkTouched, false);
  assert.deepEqual(pushed, [["close_plan", {}]]);
});

test("the answer of a guarded dialog stacked inside is not this dialog's", () => {
  const { el, ask, hook, pushed } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  hook._refuseUnsaved();
  el.fire("pk:close-ask-leave", answer({ id: "inner" }));
  assert.equal(ask.modal, true);
  assert.equal(el.modal, true);
  assert.deepEqual(pushed, []);
});

test("a dialog the server closes takes its open question with it", () => {
  const { el, ask, hook, pushed } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  hook._refuseUnsaved();
  el.dataset.show = "false";
  hook.updated();
  assert.equal(el.modal, false);
  assert.equal(ask.modal, false);
  assert.deepEqual(pushed, []);
});

test("without the question in the document 'ask' falls back to the nudge guard", () => {
  const { el, hook } = guarded({ closeGuard: "ask" }, { withQuestion: false });
  el._pkTouched = true;
  assert.equal(hook._refuseUnsaved(), true);
  assert.equal(el.animations, 1);
  // The second try within the window goes through, as with "confirm".
  el._pkRefusedAt = Date.now() - 1000;
  assert.equal(hook._refuseUnsaved(), false);
});

test("the default guard is untouched: nudge first, close on the second try", () => {
  const { el, ask, hook } = guarded({ closeGuard: "confirm" });
  el._pkTouched = true;
  assert.equal(hook._refuseUnsaved(), true);
  assert.equal(ask.modal, false);
  el._pkRefusedAt = Date.now() - 1000;
  assert.equal(hook._refuseUnsaved(), false);
});

test("the default guard hears the server's word as well", () => {
  const { hook } = guarded({ closeGuard: "confirm", unsaved: "true" });
  assert.equal(hook._refuseUnsaved(), true);
});

test("no guard, no question", () => {
  const { el, ask, hook } = guarded({ unsaved: "true" });
  el._pkTouched = true;
  assert.equal(hook._refuseUnsaved(), false);
  assert.equal(ask.modal, false);
});

test("a dialog's close runs its commands when it has them, else pushes its event", () => {
  const ran = [];
  const pushed = [];
  const hook = {
    liveSocket: { execJS: (el, js) => ran.push([el.id, js]) },
    pushEvent: (event, payload) => pushed.push([event, payload]),
  };
  pushDialogClose(hook, { id: "q", dataset: { closeJs: "[[\"dispatch\"]]" }, attributes: [] });
  assert.deepEqual(ran, [["q", "[[\"dispatch\"]]"]]);
  assert.deepEqual(pushed, []);
  pushDialogClose(hook, { id: "d", dataset: { closeEvent: "close" }, attributes: [], closest: () => null });
  assert.deepEqual(pushed, [["close", {}]]);
  pushDialogClose(hook, { id: "n", dataset: {}, attributes: [] });
  assert.equal(ran.length + pushed.length, 2);
});

test("'leave' on a dialog made unclosable meanwhile only closes the question", () => {
  const { el, ask, hook, pushed } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  hook._refuseUnsaved();
  el.dataset.closeable = "false";
  el.fire("pk:close-ask-leave", answer(el));
  assert.equal(ask.modal, false);
  assert.equal(el.modal, true);
  assert.equal(el._pkTouched, true);
  assert.deepEqual(pushed, []);
});

// ── Escape, caught on keydown ──

test("Escape on unsaved data never becomes a close request: it opens the question", () => {
  const { el, ask } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  const e = escape(el);
  docFire("keydown", e);
  assert.equal(e.prevented, 1);
  assert.equal(ask.modal, true);
  assert.equal(el.modal, true);
});

test("Escape is left to the browser when there is nothing to lose, or it is not ours", () => {
  const clean = guarded({ closeGuard: "ask" });
  clean.el.showModal();
  let e = escape(clean.el);
  docFire("keydown", e);
  assert.equal(e.prevented, 0);

  const stacked = guarded({ closeGuard: "ask" });
  stacked.el._pkTouched = true;
  stacked.el.showModal();
  e = escape({ id: "a-dialog-inside" });
  docFire("keydown", e);
  assert.equal(e.prevented, 0);
  assert.equal(stacked.ask.modal, false);

  const nudge = guarded({ closeGuard: "confirm" });
  nudge.el._pkTouched = true;
  nudge.el.showModal();
  e = escape(nudge.el);
  docFire("keydown", e);
  assert.equal(e.prevented, 0);

  const locked = guarded({ closeGuard: "ask", closeable: "false" });
  locked.el._pkTouched = true;
  locked.el.showModal();
  e = escape(locked.el);
  docFire("keydown", e);
  assert.equal(e.prevented, 0);
  assert.equal(locked.ask.modal, false);

  const composing = guarded({ closeGuard: "ask" });
  composing.el._pkTouched = true;
  composing.el.showModal();
  e = escape(composing.el, { isComposing: true });
  docFire("keydown", e);
  assert.equal(e.prevented, 0);

  const popover = guarded({ closeGuard: "ask" });
  popover.el._pkTouched = true;
  popover.el.showModal();
  popover.el.popover = true;
  e = escape(popover.el);
  docFire("keydown", e);
  assert.equal(e.prevented, 0);
  assert.equal(popover.ask.modal, false);
});

test("Escape on the question is 'stay', closed by hand so the guarded dialog gets no cancel", () => {
  const { el, ask, hook } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  hook._refuseUnsaved();
  const e = escape(ask);
  docFire("keydown", e);
  assert.equal(e.prevented, 1);
  assert.equal(e.stopped, 1);
  assert.equal(ask.modal, false);
  assert.equal(el.modal, true);
});

test("a cancel the browser will not let us refuse closes cleanly: event pushed, question gone", () => {
  const { el, ask, hook, pushed } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  hook._refuseUnsaved();
  assert.equal(ask.modal, true);
  let prevented = 0;
  el.fire("cancel", { target: el, cancelable: false, preventDefault: () => { prevented += 1; } });
  assert.equal(prevented, 0);
  assert.equal(ask.modal, false);
  assert.equal(el._pkTouched, false);
  assert.deepEqual(pushed, [["close_plan", {}]]);
});

test("a cancelable cancel on unsaved data is still refused, in both guards", () => {
  for (const guard of ["ask", "confirm"]) {
    const { el, hook, pushed } = guarded({ closeGuard: guard });
    el._pkTouched = true;
    el.showModal();
    let prevented = 0;
    el.fire("cancel", { target: el, cancelable: true, preventDefault: () => { prevented += 1; } });
    assert.equal(prevented, 1, guard);
    assert.deepEqual(pushed, [], guard);
    assert.equal(hook.el.modal, true, guard);
  }
});

// ── what counts as input ──

function field(tagName, map, more) {
  return Object.assign({ tagName: tagName, closest: (sel) => (sel in map ? map[sel] : null) }, more);
}

test("a dialog that asks counts any of its own fields, form or no form", () => {
  const d = { id: "d" };
  assert.equal(askInput(d, field("INPUT", { dialog: d })), true);
  assert.equal(askInput(d, field("SELECT", { dialog: d })), true);
  assert.equal(askInput(d, field("TEXTAREA", { dialog: d, "form[phx-submit]": {} })), true);
  assert.equal(askInput(d, field("DIV", { dialog: d }, { isContentEditable: true })), true);
  assert.equal(askInput(d, field("DIV", { dialog: d })), false);
  assert.equal(askInput(d, field("INPUT", { dialog: d }, { type: "search" })), false);
  assert.equal(askInput(d, field("INPUT", { dialog: d, "form[role=search]": {} })), false);
  assert.equal(askInput(d, field("INPUT", { dialog: { id: "inner" } })), false);
  assert.equal(askInput(d, field("INPUT", { dialog: d, "[data-close-guard]": { id: "viewer" } })), false);
  assert.equal(askInput(d, field("INPUT", { dialog: d, "[data-close-guard]": d })), true);
  assert.equal(askInput(null, field("INPUT", {})), false);
});

test("typing in a phx-change-only form trips 'ask' and leaves 'confirm' alone", () => {
  const plain = (owner) => ({ isTrusted: true, target: field("INPUT", { dialog: owner }) });
  const ask = guarded({ closeGuard: "ask" });
  ask.el.fire("input", plain(ask.el));
  assert.equal(ask.el._pkTouched, true);
  const nudge = guarded({ closeGuard: "confirm" });
  nudge.el.fire("input", plain(nudge.el));
  assert.equal(!!nudge.el._pkTouched, false);
});

// ── data-show="client" ──

test("a dialog the page owns is neither opened nor closed by a patch", () => {
  const { el, hook } = guarded({ show: "client", closeGuard: "ask" });
  assert.equal(el.modal, false);
  el.showModal();
  hook.updated();
  assert.equal(el.modal, true);
  // An `open` attribute a patch stripped is put back.
  el.open = false;
  hook.updated();
  assert.equal(el.open, true);
});

test("Escape with focus on <body> is ours while no other dialog is open over us", () => {
  const body = { closest: () => null };
  const { el, ask } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  let e = escape(null, { target: body });
  docFire("keydown", e);
  assert.equal(e.prevented, 1);
  assert.equal(ask.modal, true);
  // …and with the question up it means "stay".
  e = escape(null, { target: body });
  docFire("keydown", e);
  assert.equal(e.prevented, 1);
  assert.equal(ask.modal, false);
  assert.equal(el.modal, true);

  // Another dialog over ours (a picker opened next to it) keeps its Escape.
  const other = dialog("picker", {});
  other.modal = true;
  el._pkAskAnsweredAt = 0;
  e = escape(null, { target: body });
  docFire("keydown", e);
  assert.equal(e.prevented, 0);
  assert.equal(ask.modal, false);
});

test("Escape that closes an open list inside the dialog does not ask, and makes no close request", () => {
  const { el, ask } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  el.list = "open";
  const e = escape(el);
  docFire("keydown", e);
  assert.equal(e.prevented, 1);
  assert.equal(e.stopped, 0);
  assert.equal(ask.modal, false);
  assert.equal(el.modal, true);
});

test("a focused field handles its own Escape binding before the dialog asks", () => {
  const { el, ask } = guarded({ closeGuard: "ask", unsaved: "true" });
  el.showModal();
  const e = escape(el);
  const attrs = { "phx-keydown": "cancel_edit", "phx-key": "Escape" };
  e.target.getAttribute = (name) => attrs[name];
  docFire("keydown", e);
  assert.equal(e.prevented, 1);
  assert.equal(e.stopped, 0);
  assert.equal(ask.modal, false);

  attrs["phx-key"] = "Enter";
  docFire("keydown", escape(el, { target: e.target }));
  assert.equal(ask.modal, true);
});

test("a field bound to another key does not hide an open list's Escape binding", () => {
  const { el, ask } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  el.list = "open";
  const e = escape(el);
  const attrs = { "phx-keydown": "submit_row", "phx-key": "Enter" };
  e.target.getAttribute = (name) => attrs[name];
  docFire("keydown", e);
  assert.equal(ask.modal, false, "the list takes this Escape: no question on top of it");
});

test("a field's key binding with no phx-key hears Escape too, so the dialog does not ask", () => {
  const { el, ask } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  const e = escape(el);
  const attrs = { "phx-keydown": "edit_key" };
  e.target.getAttribute = (name) => attrs[name];
  docFire("keydown", e);
  assert.equal(ask.modal, false);
});

test("a value picked from a search picker's list counts as the person's input", () => {
  assert.equal(byPerson({ isTrusted: true }), true);
  assert.equal(byPerson({ isTrusted: false }), false);
  assert.equal(byPerson({ isTrusted: false, _pkPickerSynthetic: true }), true);

  const d = { id: "d" };
  const picked = field("INPUT", { dialog: d });
  assert.equal(askInput(d, picked, byPerson({ isTrusted: false })), false);
  assert.equal(askInput(d, picked, byPerson({ isTrusted: false, _pkPickerSynthetic: true })), true);
});

test("a hook that is destroyed takes its document listener with it", () => {
  const { hook } = guarded({ closeGuard: "ask" });
  assert.equal(docListeners.keydown.length, 1);
  hook.destroyed();
  assert.equal(docListeners.keydown.length, 0);
});

test("a date field's own value event counts though a script dispatches it; other scripted events do not", () => {
  const d = { id: "d" };
  const date = field("INPUT", { dialog: d }, { dataset: { dateValue: "" } });
  assert.equal(askInput(d, date, false), true);
  assert.equal(askInput(d, field("INPUT", { dialog: d }, { dataset: {} }), false), false);
  assert.equal(askInput(d, field("INPUT", { dialog: d }), false), false);
  assert.equal(askInput(d, field("INPUT", { dialog: d }), true), true);
});

test("a binding on a hidden element takes nothing: Escape asks", () => {
  const { el, ask } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  el.list = "hidden";
  docFire("keydown", escape(el));
  assert.equal(ask.modal, true);
});

test("a cancel that bubbles up from a file input is not a request to close the dialog", () => {
  for (const guard of ["ask", "confirm"]) {
    const { el, ask, pushed } = guarded({ closeGuard: guard });
    el._pkTouched = true;
    el.showModal();
    let prevented = 0;
    el.fire("cancel", { target: { id: "file-input" }, cancelable: false, preventDefault: () => { prevented += 1; } });
    assert.equal(prevented, 0, guard);
    assert.equal(el._pkTouched, true, guard);
    assert.equal(ask.modal, false, guard);
    assert.deepEqual(pushed, [], guard);
  }
});

test("Escape from <body> with a dialog stacked inside ours is that dialog's", () => {
  const { el, ask } = guarded({ closeGuard: "ask" });
  el._pkTouched = true;
  el.showModal();
  const inner = dialog("inner", {});
  inner.modal = true;
  const e = escape(null, { target: { closest: () => null } });
  docFire("keydown", e);
  assert.equal(e.prevented, 0);
  assert.equal(ask.modal, false);
});

// ── Top-layer children that are not <dialog>: the picker viewer's popover ──

// A `manual` popover child of a host dialog (the picker viewer's shape): up
// in the top layer while shown, and carrying the guard answer its ViewerKeydown
// hook leaves on the element. A popover does NOT make the host inert, so the
// host's backdrop click can land while it is open.
function popoverChild(host, refuse) {
  const el = {
    tagName: "DIV",
    dataset: {},
    shown: false,
    hides: 0,
    matches: (selector) => (selector === ":popover-open" ? el.shown : false),
    hidePopover: () => { el.shown = false; el.hides += 1; },
    contains: () => false,
  };
  if (refuse) el._pkRefuseUnsaved = () => refuse;
  host.children.push(el);
  return el;
}

test("a backdrop click asks an open popover child's guard before the host closes", () => {
  const { el } = guarded({ closeGuard: "confirm" });
  const pop = popoverChild(el, true);
  pop.shown = true;
  el.showModal();
  el.fire("pointerdown", { target: el });
  el.fire("pointerup", { target: el });
  el.fire("click", { target: el });
  assert.equal(el.closes, 0, "the popover's refusal holds the host open");
  pop._pkRefuseUnsaved = () => false;
  el.fire("pointerdown", { target: el });
  el.fire("pointerup", { target: el });
  el.fire("click", { target: el });
  assert.equal(el.closes, 1, "a clean popover child lets the host close");
});

test("a cancel relayed to a popover child asks its guard, else hides the popover and keeps the host", () => {
  const { el, pushed } = guarded({ closeGuard: "confirm" });
  const pop = popoverChild(el, true);
  pop.dataset.closeEvent = "close_viewer";
  pop.closest = () => ({
    hasAttribute: (name) => name === "data-phx-component",
    getAttribute: () => "42",
  });
  pop.shown = true;
  el.showModal();
  let prevented = 0;
  el.fire("cancel", { target: el, cancelable: true, preventDefault: () => { prevented += 1; } });
  assert.equal(prevented, 1);
  assert.equal(pop.hides, 0, "a refusal stops the relay");
  assert.deepEqual(pushed, []);
  assert.equal(el.closes, 0);
  pop._pkRefuseUnsaved = () => false;
  el.fire("cancel", { target: el, cancelable: true, preventDefault: () => {} });
  assert.equal(pop.hides, 1, "the popover leaves the top layer");
  assert.equal(el.closes, 0, "the host stays open — the child was the close");
  assert.deepEqual(pushed, [["close_viewer", {}, 42]], "the child component closes its viewer");
});

"use strict";

// Unit tests for the paste-to-upload section of priv/static/assets/phoenix_kit.js:
// which file input a pasted file goes to, when a paste is left to the field it
// was made in, and the name a pasted bitmap gets.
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

global.document = {
  documentElement: stubElement(),
  head: stubElement(),
  body: stubElement(),
  createElement: stubElement,
  createTextNode: () => ({}),
  getElementById: () => null,
  querySelector: () => null,
  querySelectorAll: () => [],
  addEventListener: noop,
  removeEventListener: noop,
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

const { pasteIsTheFields, pasteUploadInput, pastedFileName } =
  require("../../priv/static/assets/phoenix_kit.js");

function fileInput(extra) {
  return Object.assign({ type: "file", disabled: false }, extra);
}

// A zone: `ref` makes it a phx-drop-target; without one it is the media
// browser's listing, whose input is found walking outward.
function zone(opts) {
  return {
    shown: opts.shown !== false,
    hovered: opts.hovered === true,
    children: opts.children || [],
    parentElement: opts.parent || null,
    getClientRects() { return this.shown ? [{}] : []; },
    getAttribute: (name) => (name === "phx-drop-target" ? opts.ref || null : null),
    querySelector: () => opts.inside || null,
    matches(query) { return query === ":hover" && this.hovered; },
    contains(el) { return el === this || this.children.indexOf(el) !== -1; },
  };
}

function page(zones, inputs, overlays) {
  return {
    getElementById: (id) => (inputs || {})[id] || null,
    querySelectorAll: (query) => (query.indexOf("dialog") === 0 ? overlays || [] : zones),
  };
}

function overlay(inside) {
  return { getClientRects: () => [{}], contains: (el) => inside.indexOf(el) !== -1 };
}

test("the only drop zone on the page takes the paste", () => {
  const input = fileInput();
  assert.equal(pasteUploadInput(page([zone({ ref: "u1" })], { u1: input }), null), input);
});

test("the media browser's listing finds its input walking outward", () => {
  const input = fileInput();
  const browser = { querySelector: () => input, parentElement: null };
  const listing = zone({ parent: browser });
  assert.equal(pasteUploadInput(page([listing]), null), input);
});

test("two zones of one input are one target", () => {
  const input = fileInput();
  const doc = page([zone({ ref: "u1" }), zone({ inside: input })], { u1: input });
  assert.equal(pasteUploadInput(doc, null), input);
});

test("a hidden zone, a disabled input and an input that is no file input take nothing", () => {
  const input = fileInput();
  assert.equal(pasteUploadInput(page([zone({ ref: "u1", shown: false })], { u1: input }), null), null);
  assert.equal(pasteUploadInput(page([zone({ ref: "u1" })], { u1: fileInput({ disabled: true }) }), null), null);
  assert.equal(pasteUploadInput(page([zone({ ref: "u1" })], { u1: { type: "text" } }), null), null);
  assert.equal(pasteUploadInput(page([zone({ ref: "gone" })], {}), null), null);
});

test("with a dialog open only a zone inside it takes the paste", () => {
  const behind = fileInput();
  const picker = fileInput();
  const pageZone = zone({ ref: "behind" });
  const pickerZone = zone({ ref: "picker" });
  const inputs = { behind: behind, picker: picker };

  assert.equal(pasteUploadInput(page([pageZone, pickerZone], inputs, [overlay([pickerZone])]), null), picker);
  // A dialog with no zone of its own: nothing is uploaded into the page behind.
  assert.equal(pasteUploadInput(page([pageZone], inputs, [overlay([])]), null), null);
  // The viewer opened over the picker covers the picker's zone too.
  assert.equal(
    pasteUploadInput(page([pageZone, pickerZone], inputs, [overlay([pickerZone]), overlay([])]), null),
    null
  );
});

test("between two inputs the zone pointed at wins, then the one clicked in, else none", () => {
  const first = fileInput();
  const second = fileInput();
  const inputs = { a: first, b: second };
  const clicked = {};

  assert.equal(pasteUploadInput(page([zone({ ref: "a" }), zone({ ref: "b" })], inputs), null), null);
  assert.equal(
    pasteUploadInput(page([zone({ ref: "a" }), zone({ ref: "b", hovered: true })], inputs), null),
    second
  );
  assert.equal(
    pasteUploadInput(page([zone({ ref: "a", children: [clicked] }), zone({ ref: "b" })], inputs), clicked),
    first
  );
});

test("a paste into an editor or a text field with text is left to it", () => {
  const field = (tag, type) => ({ tagName: tag, getAttribute: () => type || null });
  const files = ["Files"];
  const text = ["text/plain", "Files"];

  assert.equal(pasteIsTheFields({ tagName: "DIV", isContentEditable: true }, files), true);
  assert.equal(pasteIsTheFields(field("TEXTAREA"), text), true);
  assert.equal(pasteIsTheFields(field("INPUT"), text), true);
  assert.equal(pasteIsTheFields(field("INPUT", "search"), text), true);
  // Files alone can do nothing in a text field: they upload.
  assert.equal(pasteIsTheFields(field("INPUT"), files), false);
  assert.equal(pasteIsTheFields(field("TEXTAREA"), files), false);
  // Not a place text goes.
  assert.equal(pasteIsTheFields(field("INPUT", "checkbox"), text), false);
  assert.equal(pasteIsTheFields(field("BUTTON"), text), false);
  assert.equal(pasteIsTheFields({ tagName: "BODY" }, text), false);
  assert.equal(pasteIsTheFields(null, text), false);
});

test("a pasted bitmap is named for the time it was pasted, other files keep their name", () => {
  const at = new Date(2026, 11, 2, 9, 5, 7);
  assert.equal(pastedFileName("image.png", at, 0), "pasted-2026-12-02-090507.png");
  assert.equal(pastedFileName("image.png", at, 1), "pasted-2026-12-02-090507-2.png");
  assert.equal(pastedFileName("Beach.png", at, 0), "Beach.png");
});

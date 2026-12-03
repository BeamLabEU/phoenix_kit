"use strict";

// Unit tests for the pure `fitPageSize` helper behind the PageSizeAutoFit
// hook in priv/static/assets/phoenix_kit.js. Same global stubbing as
// push_to_owner.test.cjs — the bundle is browser code.
//
// Run: mix test.js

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
global.window = {
  addEventListener: noop,
  removeEventListener: noop,
  matchMedia: () => ({ matches: false, addEventListener: noop, addListener: noop }),
  location: { href: "http://localhost/", origin: "http://localhost" },
  localStorage: { getItem: () => null, setItem: noop, removeItem: noop },
  document: global.document,
};
// Node >= 21 defines a global `navigator` as a getter-only accessor
// property, so a plain assignment throws; redefine it instead.
Object.defineProperty(global, "navigator", {
  value: { userAgent: "node" },
  configurable: true,
  writable: true,
});
global.localStorage = global.window.localStorage;
global.MutationObserver = class { observe() {} disconnect() {} };
global.IntersectionObserver = class { observe() {} disconnect() {} };

const { fitPageSize, fitGridSize } = require("../../priv/static/assets/phoenix_kit.js");

const OPTIONS = ["10", "25", "50", "100"];

test("picks the largest option that fits", () => {
  assert.equal(fitPageSize(40 * 30, 30, OPTIONS), 25); // 40 rows fit → 25
  assert.equal(fitPageSize(60 * 30, 30, OPTIONS), 50);
  assert.equal(fitPageSize(500 * 30, 30, OPTIONS), 100); // clamped to max
});

test("never goes below the smallest option", () => {
  assert.equal(fitPageSize(3 * 30, 30, OPTIONS), 10);
  assert.equal(fitPageSize(-100, 30, OPTIONS), 10);
});

test("degenerate row height falls back to the smallest option", () => {
  assert.equal(fitPageSize(1000, 0, OPTIONS), 10);
  assert.equal(fitPageSize(1000, NaN, OPTIONS), 10);
});

test("unsorted or junk options are tolerated", () => {
  assert.equal(fitPageSize(30 * 30, 30, ["50", "10", "x", "25"]), 25);
  assert.equal(fitPageSize(1000, 30, []), null);
});

// `fitGridSize` — Auto for a grid of tiles (`data-fit="grid"`): every row full.

test("a grid page is the columns times the rows that show", () => {
  // 8 columns, tiles 148 px + a 12 px gap, a 700 px scroll area: 4 rows.
  assert.equal(fitGridSize(8, 700, 160, 12), 32);
  // A phone: 3 columns, 6 rows of 120 + 12 in 780 px.
  assert.equal(fitGridSize(3, 780, 132, 12), 18);
});

test("the last row needs no gap below it", () => {
  // 3 rows of 100 + 10 fit in 320 px once the trailing gap is not counted.
  assert.equal(fitGridSize(4, 320, 110, 10), 12);
});

test("a grid page is always at least one full row", () => {
  assert.equal(fitGridSize(5, 50, 200, 12), 5);
  assert.equal(fitGridSize(5, 800, 0, 12), 5);
  assert.equal(fitGridSize(0, 800, 100, 0), 8);
});

test("folders above the files take cells: the files fill the rest of the rows", () => {
  // 4 rows of 5; 7 folders take a row and two cells, 13 files end the 4th row.
  assert.equal(fitGridSize(5, 640, 160, 12, 7), 13);
});

test("folders that leave less than a row: a screen of files after them", () => {
  // 3 rows of 5 show; 14 folders leave one cell. The page is 15 cells of
  // files that start in that cell: 1 + two full rows.
  assert.equal(fitGridSize(5, 480, 160, 12, 14), 11);
  // Folders past the screen, ending on a full row: three rows of files.
  assert.equal(fitGridSize(5, 480, 160, 12, 20), 15);
  // One row shows, 7 folders: the files finish the folders' row.
  assert.equal(fitGridSize(5, 160, 160, 12, 7), 3);
});

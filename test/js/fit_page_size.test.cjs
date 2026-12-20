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

// The hook itself, over a fake page: a scroll area of `height` px holding the
// grid at `gridTop`, tiles `tile` px high in `columns` columns (no gap), and
// the footer `bar` px high under it. `pushed` collects what it sends.
const Hook = window.PhoenixKitHooks.PageSizeAutoFit;

const rect = (box) => () => ({ top: 0, width: 800, height: 0, ...box });

function page(options = {}) {
  const state = {
    height: 700, width: 800, gridTop: 60, tile: 100, columns: 4, bar: 50,
    taken: 0, screen: false, ...options,
  };
  const observers = [];
  const pushed = [];
  const box = {
    parentElement: null,
    scrollTop: 0,
    get clientHeight() { return state.height; },
    get clientWidth() { return state.width; },
    getBoundingClientRect: rect({ top: 0 }),
    overflow: "auto",
  };
  const cell = (taken) => ({
    dataset: taken ? { fitTaken: "" } : {},
    getBoundingClientRect: () => ({ height: state.tile }),
  });
  const cells = [...Array(state.taken)].map(() => cell(true)).concat(cell(false));
  const grid = {
    parentElement: box,
    dataset: state.screen ? { fitScreen: "" } : {},
    children: cells,
    lastElementChild: cells[cells.length - 1],
    getBoundingClientRect: () => ({ top: state.gridTop, width: state.width }),
  };
  const bar = { getBoundingClientRect: () => ({ height: state.bar }) };
  const byId = { files: grid, pager: bar };

  global.document.getElementById = (id) => byId[id] || null;
  window.innerHeight = 2000;
  window.scrollY = 0;
  global.getComputedStyle = (el) =>
    el === grid
      ? { display: "grid", gridTemplateColumns: "1px ".repeat(state.columns).trim(), rowGap: "0px" }
      : { overflowY: el.overflow || "visible", paddingBottom: "0px", marginTop: "0px", marginBottom: "0px" };
  global.ResizeObserver = class {
    constructor(callback) { this.callback = callback; this.targets = []; observers.push(this); }
    observe(target) { this.targets.push(target); }
    disconnect() { this.targets = []; }
  };

  const hook = Object.create(Hook);
  hook.el = {
    id: "pager-per-page",
    dataset: { auto: "true", fit: "grid", tableId: "files", event: "change_per_page" },
    closest: () => null,
    getAttribute: () => null,
  };
  hook.pushEvent = (_event, payload) => pushed.push(payload.per_page);
  hook.pushEventTo = (_target, _event, payload) => pushed.push(payload.per_page);

  // The observer fires; the debounced measure follows.
  const resized = (t) => {
    observers[observers.length - 1].callback();
    t.mock.timers.tick(300);
  };
  return { hook, state, pushed, observers, box, bar, grid, resized };
}

// 700 px less the grid's top (60), the footer (50) and 4 px: 586, five rows.

test("the hook measures the grid between its top and the footer", () => {
  const { hook, pushed } = page();
  hook.mounted();
  assert.equal(hook.gridSize(), 20);
  assert.deepEqual(pushed, ["20"]);
});

test("folder tiles take cells of the grid", () => {
  const { hook } = page({ taken: 3 });
  hook.mounted();
  assert.equal(hook.gridSize(), 17);
});

test("Albums under its piles: a screen of tiles, wherever the grid starts", () => {
  for (const gridTop of [60, 650, 3000]) {
    const { hook } = page({ screen: true, gridTop });
    hook.mounted();
    assert.equal(hook.gridSize(), 24, `grid at ${gridTop}`); // 646 px: six rows
  }
  // Without the mark the grid's own top counts: one row is what is left.
  const { hook } = page({ gridTop: 540 });
  hook.mounted();
  assert.equal(hook.gridSize(), 4);
});

// 700 px less the footer (50) and 4 px: 646, six rows of 100.

test("a grid that starts where no row of files shows gets a screen of them", () => {
  // At 620 the first row would end under the footer, at 3000 it is far below
  // the area: no page fits unscrolled, so a page is one screen of rows.
  for (const gridTop of [620, 3000]) {
    const { hook } = page({ gridTop });
    hook.mounted();
    assert.equal(hook.gridSize(), 24, `grid at ${gridTop}`);
  }
});

test("a list that starts low is a screen of rows, not one file a page", () => {
  // The list view's Auto measures a table body: one column of 50 px rows.
  const { hook, grid } = page({ gridTop: 620, tile: 50 });
  const computed = global.getComputedStyle;
  global.getComputedStyle = (el) => (el === grid ? { display: "table-row-group" } : computed(el));
  hook.mounted();
  assert.equal(hook.gridSize(), 12);
  global.getComputedStyle = computed;
});

test("folders are still counted when the grid starts low", () => {
  // A screen is 24 cells; 3 folders take three of them.
  const { hook } = page({ gridTop: 620, taken: 3 });
  hook.mounted();
  assert.equal(hook.gridSize(), 21);
});

test("a patch of the select measures again, and pushes only a new answer", () => {
  const { hook, state, pushed } = page();
  hook.mounted();
  hook.updated();
  assert.deepEqual(pushed, ["20"]);
  state.gridTop = 260; // something now stands above the files
  hook.updated();
  assert.deepEqual(pushed, ["20", "12"]);
});

test("after a reconnect the size is sent again, even the same one", () => {
  const { hook, pushed } = page();
  hook.mounted();
  hook.reconnected();
  assert.deepEqual(pushed, ["20", "20"]);
});

test("taken out of the page, its observers firing push nothing", (t) => {
  // A page working offline holds LiveView's elements aside while it shows a
  // kept folder: with no component around it, a push would reach the
  // LiveView, which has no such event.
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { hook, state, pushed, resized } = page();
  hook.mounted();
  assert.deepEqual(pushed, ["20"]);
  hook.el.isConnected = false;
  state.width = 600;
  state.gridTop = 260;
  resized(t);
  hook.reconnected();
  assert.deepEqual(pushed, ["20"]);
  hook.el.isConnected = true;
  hook.reconnected();
  assert.deepEqual(pushed, ["20", "12"]);
});

test("a table's Auto (an admin list) sends nothing on a reconnect", () => {
  const { hook, pushed } = page();
  hook.mounted();
  delete hook.el.dataset.fit;
  hook.reconnected();
  assert.deepEqual(pushed, ["20"]);
});

test("a number picked by hand stops the measuring until Auto is back", () => {
  const { hook, pushed } = page();
  hook.mounted();
  hook.el.dataset.auto = "false";
  hook.updated();
  hook.reconnected();
  assert.deepEqual(pushed, ["20"]);
  hook.el.dataset.auto = "true";
  hook.updated();
  assert.deepEqual(pushed, ["20", "20"]);
});

test("the scroll area's width and the footer are observed", () => {
  const { hook, observers, box, bar } = page();
  hook.mounted();
  assert.equal(observers.length, 1);
  assert.deepEqual(observers[0].targets, [box, bar]);
});

test("a change of width measures again; of height alone, not", (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { hook, state, pushed, resized } = page();
  hook.mounted();
  state.height = 900;
  resized(t);
  assert.deepEqual(pushed, ["20"]);
  state.width = 1000;
  state.columns = 5;
  resized(t);
  assert.deepEqual(pushed, ["20", "35"]);
});

test("page buttons appearing in the footer measure again", (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { hook, state, pushed, resized } = page();
  hook.mounted();
  state.bar = 150; // the buttons, on a line of their own
  resized(t);
  assert.deepEqual(pushed, ["20", "16"]);
});

test("a footer that shrinks does not, so it cannot go round", (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { hook, state, pushed, resized } = page({ bar: 150 });
  hook.mounted();
  state.bar = 50;
  resized(t);
  state.bar = 150;
  resized(t);
  assert.deepEqual(pushed, ["16"]);
});

test("zero-height unpainted tiles push nothing instead of jumping to the cap", () => {
  const { hook, pushed } = page({ tile: 0 });
  hook.mounted();
  assert.equal(hook.gridSize(), null);
  assert.deepEqual(pushed, []);
});

// A rows-mode page (an admin list's `auto_fit` without `fit: "grid"`): the
// hook's `tableId` names a table whose first row is `row` px high, at
// `tableTop` in the viewport (window scroll) or inside a scroll area.
function rowsPage(options = {}) {
  const state = { height: 800, tableTop: 100, row: 20, scrollTop: 0, ...options };
  const pushed = [];
  const rowEl = { getBoundingClientRect: () => ({ height: state.row }) };
  const box = state.box === undefined ? null : {
    parentElement: null,
    overflow: "auto",
    scrollTop: state.scrollTop,
    get clientHeight() { return state.height; },
    getBoundingClientRect: () => ({ top: 0 }),
  };
  const table = {
    parentElement: box,
    querySelector: (sel) => (sel === "tbody tr" ? rowEl : null),
    getBoundingClientRect: () => ({ top: state.tableTop, width: 800 }),
  };
  global.document.getElementById = (id) => (id === "files" ? table : null);
  window.innerHeight = 800;
  window.scrollY = 0;
  global.getComputedStyle = (el) => ({ overflowY: (el && el.overflow) || "visible" });
  const hook = Object.create(Hook);
  hook.el = {
    id: "pager-per-page",
    dataset: { auto: "true", tableId: "files", event: "change_per_page", options: "10,25,50,100" },
    closest: () => null,
    getAttribute: () => null,
  };
  hook.pushEvent = (_e, p) => pushed.push(p.per_page);
  hook.pushEventTo = (_t, _e, p) => pushed.push(p.per_page);
  return { hook, pushed, state };
}

test("rows mode: the table's top in the viewport counts against the window", () => {
  const { hook, pushed } = rowsPage({ tableTop: 100, row: 20 });
  hook.mounted();
  // 800 - 100 - 96 = 604 px -> 30 rows -> 25
  assert.deepEqual(pushed, ["25"]);
});

test("rows mode: a page scrolled past the table's top does not count the room above the fold", () => {
  const { hook, pushed } = rowsPage({ tableTop: -300, row: 20 });
  hook.mounted();
  // top clamps to 0: 800 - 96 = 704 px -> 35 rows -> 25 (not 50)
  assert.deepEqual(pushed, ["25"]);
});

test("rows mode: a table inside its own scroll area is measured in the area's content space", () => {
  // The area is 500 px high, scrolled 200 px down; the table starts 50 px
  // into its content, so its viewport top is 0 + 50 - 200 = -150.
  const { hook, pushed } = rowsPage({ height: 500, tableTop: -150, scrollTop: 200, box: true, row: 20 });
  hook.mounted();
  // top = -150 - 0 + 200 = 50; height = min(500, 800) = 500 -> 500-50-96 = 354 -> 17 rows -> 10
  assert.deepEqual(pushed, ["10"]);
});

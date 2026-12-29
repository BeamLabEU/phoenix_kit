// The upload manager's rows while the panel is shrunk. A batch that ends
// cleanly shrinks the panel to one line; the rows are then not redrawn in
// full, but each still has to carry its file's current state. A host form
// (the agent Dock's composer) refuses to send while a row says "queued" or
// "uploading", so a row frozen at the moment the panel shrank held the send
// back until the user opened the panel. The hook's render is driven here
// against a stand-in page.
//
//   node --test test/js/upload_manager_collapsed_rows.test.cjs

const fs = require("fs");
const path = require("path");
const assert = require("node:assert");
const { test } = require("node:test");

const SOURCE = path.join(
  __dirname, "..", "..", "priv", "static", "assets", "phoenix_kit_upload_manager.js"
);

const dom = { querySelector: () => null, getElementById: () => null };

function load() {
  const window = {};
  new Function("window", "document", fs.readFileSync(SOURCE, "utf8"))(window, dom);
  return window;
}

const win = load();
const { UploadQueue } = win.PhoenixKitUploadManager;
const Hook = win.PhoenixKitHooks.UploadManager;

// Just enough of an element for the hook's drawing code.
class Node {
  constructor() {
    this.dataset = {};
    this.hidden = false;
    this.textContent = "";
    this.title = "";
    this.value = 0;
    this.max = 0;
    this.children = [];
    this.parent = null;
    this.parts = {};
    const classes = new Set();
    this.classList = {
      toggle: (name, on) => (on ? classes.add(name) : classes.delete(name)),
      contains: (name) => classes.has(name)
    };
  }
  querySelector(sel) {
    return this.parts[sel] || (this.parts[sel] = new Node());
  }
  setAttribute() {}
  get firstChild() { return this.children[0] || null; }
  get nextSibling() {
    if (!this.parent) return null;
    const at = this.parent.children.indexOf(this);
    return this.parent.children[at + 1] || null;
  }
  insertBefore(node, ref) {
    if (node.parent) node.parent.children.splice(node.parent.children.indexOf(node), 1);
    node.parent = this;
    const at = ref ? this.children.indexOf(ref) : -1;
    if (at < 0) this.children.push(node); else this.children.splice(at, 0, node);
    return node;
  }
  appendChild(node) { return this.insertBefore(node, null); }
  remove() {
    if (this.parent) this.parent.children.splice(this.parent.children.indexOf(this), 1);
    this.parent = null;
  }
  cloneNode() { return new Node(); }
}

function hook() {
  const h = Object.create(Hook);
  h.el = new Node();
  h.list = new Node();
  h.rowTemplate = { content: { firstElementChild: new Node() } };
  h.rowEls = {};
  h.labels = {};
  h.leftovers = [];
  h.collapsed = false;
  h.wasLive = false;
  h.resumable = false;
  h.queue = new UploadQueue({ cap: 1 });
  return h;
}

const states = (h) => h.list.children.map((li) => li.dataset.state);
const busy = (h) => h.list.children.some((li) => li.dataset.state === "queued" || li.dataset.state === "uploading");

test("a batch that ends cleanly shrinks the panel and its rows say done", () => {
  const h = hook();
  h.queue.add([{ name: "sheet.png", size: 1000, lastModified: 1 }]);
  const [it] = h.queue.next(1000);
  h.render(1000);
  assert.strictEqual(h.collapsed, false);
  assert.deepStrictEqual(states(h), ["uploading"]);

  h.queue.observe([{ ref: "r1", key: it.key, size: 1000, progress: 100, done: true, error: "" }], 1250);
  h.render(1250);
  assert.strictEqual(h.collapsed, true, "a clean finish shrinks the panel");
  assert.strictEqual(h.list.hidden, true);
  assert.deepStrictEqual(states(h), ["done"], "the shrunk panel's row is not left at uploading");
  assert.strictEqual(busy(h), false);
});

// A host that lists a file as failed may say why in its own words.
test("a failed row shows the sentence the host gave, and drops it on a retry", () => {
  const h = hook();
  h.queue.add([{ name: "a.png", size: 1000, lastModified: 1 }]);
  const [it] = h.queue.next(1000);
  h.entriesId = "entries";
  const span = {
    dataset: {
      ref: "r1", key: it.key, size: "1000", progress: "0", done: "false",
      error: "not_saved", errorMessage: "The server could not save it."
    }
  };
  dom.getElementById = () => ({ querySelectorAll: () => [span] });

  h.queue.observe(h._rows(), 1250);
  dom.getElementById = () => null;
  h.render(1250);

  const status = () => h.list.children[0].querySelector('[data-role="status"]').textContent;
  assert.deepStrictEqual(states(h), ["failed"]);
  assert.strictEqual(status(), "The server could not save it.");
  const cut = () => h.list.children[0].querySelector('[data-role="status"]').classList.contains("truncate");
  assert.strictEqual(cut(), false, "the sentence is shown whole");

  h.queue.retry(it.id);
  h.queue.observe([], 1500);
  h.render(1500);
  assert.notStrictEqual(status(), "The server could not save it.");
  assert.strictEqual(cut(), true, "any other status stays on one line");
});

test("minimised mid-batch, rows still follow their files", () => {
  const h = hook();
  h.queue.add([
    { name: "a.png", size: 1000, lastModified: 1 },
    { name: "b.png", size: 1000, lastModified: 2 }
  ]);
  const [a] = h.queue.next(1000);
  h.render(1000);
  h.collapsed = true; // the user shrinks it while files are moving
  h.render(1000);
  assert.deepStrictEqual(states(h), ["uploading", "queued"]);

  h.queue.observe([{ ref: "r1", key: a.key, size: 1000, progress: 100, done: true, error: "" }], 1250);
  const [b] = h.queue.next(1250);
  h.render(1250);
  assert.strictEqual(h.collapsed, true, "minimised mid-batch stays minimised");
  assert.deepStrictEqual(states(h).sort(), ["done", "uploading"]);
  assert.strictEqual(busy(h), true, "one file is still moving");

  h.queue.observe([{ ref: "r2", key: b.key, size: 1000, progress: 100, done: true, error: "" }], 1500);
  h.render(1500);
  assert.deepStrictEqual(states(h), ["done", "done"]);
  assert.strictEqual(busy(h), false);
});

test("a file added while the panel is shrunk gets a row, a cleared one loses it", () => {
  const h = hook();
  h.collapsed = true;
  h.wasLive = true; // a batch is on and the panel was shrunk by hand
  h.queue.add([
    { name: "late.png", size: 1000, lastModified: 3 },
    { name: "kept.png", size: 1000, lastModified: 4 }
  ]);
  h.render(1000);
  assert.deepStrictEqual(states(h), ["queued", "queued"]);
  h.queue.cancel(h.queue.items[0].id); // the first file is cancelled...
  h.queue.clearFinished(); // ...and cleared from the list
  assert.strictEqual(h.queue.items.length, 1);
  h.render(1000);
  assert.deepStrictEqual(states(h), ["queued"]);
  assert.deepStrictEqual(Object.keys(h.rowEls), [String(h.queue.items[0].id)]);
});

test("shrunk, the light pass leaves the rows' text, bars and buttons alone", () => {
  const h = hook();
  h.queue.add([{ name: "a.png", size: 1000, lastModified: 1 }]);
  h.queue.next(1000);
  h.render(1000);
  const li = h.list.children[0];
  assert.strictEqual(li.querySelector('[data-role="status"]').textContent, "0% · 1.0 KB");

  h.collapsed = true;
  li.querySelector('[data-role="status"]').textContent = "kept";
  li.querySelector('[data-role="progress"]').value = 77;
  h.render(1250);
  assert.strictEqual(h.list.children[0], li, "the row is the same one");
  assert.strictEqual(li.dataset.state, "uploading");
  assert.strictEqual(
    li.querySelector('[data-role="status"]').textContent, "kept",
    "a shrunk render is not the full redraw"
  );
  assert.strictEqual(li.querySelector('[data-role="progress"]').value, 77, "nor does it redraw the bar");
});

test("the queue emptying while shrunk drops the last rows", () => {
  const h = hook();
  h.queue.add([{ name: "sheet.png", size: 1000, lastModified: 1 }]);
  const [it] = h.queue.next(1000);
  h.render(1000);
  h.queue.observe([{ ref: "r1", key: it.key, size: 1000, progress: 100, done: true, error: "" }], 1250);
  h.render(1250);
  assert.strictEqual(h.collapsed, true);
  assert.deepStrictEqual(states(h), ["done"]);

  h.queue.dismiss(); // the one control a shrunk panel keeps
  h.render(1500);
  assert.strictEqual(h.el.hidden, true);
  assert.strictEqual(h.list.children.length, 0, "no row is left in the hidden list");
  assert.deepStrictEqual(Object.keys(h.rowEls), []);
});

test("the queue emptying with the panel open and files remembered drops the rows", () => {
  const h = hook();
  h.queue.add([{ name: "sheet.png", size: 1000, lastModified: 1 }]);
  const [it] = h.queue.next(1000);
  h.render(1000);
  h.queue.observe([{ ref: "r1", key: it.key, size: 1000, progress: 100, done: true, error: "" }], 1250);
  h.render(1250);
  h.collapsed = false; // the person opens the panel again
  h.render(1250);
  assert.deepStrictEqual(states(h), ["done"]);

  h.leftovers = [{ name: "old.mp4", size: 5000, lastModified: 9 }]; // the "unfinished" notice
  h.queue.clearFinished(); // "Clear finished" empties the queue
  h.render(1500);
  assert.strictEqual(h.el.hidden, false, "the unfinished notice stays");
  assert.strictEqual(h.list.children.length, 0);
  assert.deepStrictEqual(Object.keys(h.rowEls), []);
});

test("opening the panel again draws the rows in full", () => {
  const h = hook();
  h.queue.add([{ name: "sheet.png", size: 1000, lastModified: 1 }]);
  const [it] = h.queue.next(1000);
  h.render(1000);
  h.queue.observe([{ ref: "r1", key: it.key, size: 1000, progress: 100, done: true, error: "" }], 1250);
  h.render(1250);
  h.collapsed = false;
  h.render(1250);
  const li = h.list.children[0];
  assert.strictEqual(li.dataset.state, "done");
  assert.strictEqual(li.querySelector('[data-role="status"]').textContent, "st_done · 1.0 KB");
});

// The same drawing code, for what a waiting row says.
test("a row waiting behind files that hold every place says why, until one is free", () => {
  const h = hook();
  h.resumable = true;
  h.queue = new UploadQueue({ cap: 2, limit: 2, resumable: true });
  h.labels = { st_queued: "Waiting", st_queued_held: "Waiting: a paused file holds the place" };
  h.queue.tune.target = 2;
  const [a, b, c] = h.queue.add([
    { name: "a.png", size: 1000, lastModified: 1 },
    { name: "b.png", size: 1000, lastModified: 2 },
    { name: "c.png", size: 1000, lastModified: 3 }
  ]);
  const rows = () => [a, b].map((it, at) => (
    { ref: `r${at + 1}`, key: it.key, size: 1000, progress: 40, done: false, error: "" }
  ));
  const status = (it) => h.rowEls[it.id].querySelector('[data-role="status"]');
  const draw = (at) => { h.render(at); return status(c).textContent; };

  h.queue.next(1000);
  h.queue.observe(rows(), 1100);
  assert.strictEqual(draw(1100), "Waiting", "an ordinary wait for the two being sent");

  h.queue.pause(a.id);
  assert.strictEqual(draw(1200), "Waiting", "one place held, the other is being sent");

  h.queue.pause(b.id);
  assert.strictEqual(draw(1300), "Waiting: a paused file holds the place");
  assert.strictEqual(status(c).title, "Waiting: a paused file holds the place", "readable when cut off");

  h.queue.resume(a.id);
  assert.strictEqual(draw(1400), "Waiting");
  assert.strictEqual(status(c).title, "");

  h.queue.pause(a.id);
  assert.strictEqual(draw(1500), "Waiting: a paused file holds the place");
  h.queue.cancel(a.id);
  assert.strictEqual(draw(1600), "Waiting", "a cancelled file gives its place up");
});

test("a place held by a skipped file is not called a pause", () => {
  const h = hook();
  h.resumable = true;
  h.queue = new UploadQueue({ cap: 1, limit: 1, resumable: true });
  h.labels = { st_queued: "Waiting", st_queued_held: "Waiting: a paused file holds the place" };
  const [a, b] = h.queue.add([
    { name: "a.png", size: 1000, lastModified: 1 },
    { name: "b.png", size: 1000, lastModified: 2 }
  ]);
  h.queue.next(1000);
  h.queue.observe([{ ref: "r1", key: a.key, size: 1000, progress: 40, done: false, error: "" }], 1100);
  // Pause all first: nothing is given up while nothing would be sent.
  h.queue.pauseAll();
  h.queue.skip(a.id);
  h.render(1200);
  assert.strictEqual(h.rowEls[b.id].querySelector('[data-role="status"]').textContent, "Waiting");
});

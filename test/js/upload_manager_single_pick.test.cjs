// A pick from the file chooser fires `input`, then `change`. The manager takes
// the files on `input`, clears the input and feeds them back at once. LiveView
// empties a `multiple` input after that feed, but a single-file input keeps
// the file it was fed, so the chooser's `change` found it there and the same
// file was queued a second time (one row uploaded, the other stuck at 0%).
//
//   node --test test/js/upload_manager_single_pick.test.cjs

const fs = require("fs");
const path = require("path");
const assert = require("node:assert");
const { test } = require("node:test");

const SOURCE = path.join(
  __dirname, "..", "..", "priv", "static", "assets", "phoenix_kit_upload_manager.js"
);

function Event(type, init) { this.type = type; this.bubbles = !!(init && init.bubbles); }
function DataTransfer() {
  const files = [];
  this.files = files;
  this.items = { add: (f) => files.push(f) };
}

function load() {
  const window = { PhoenixKitHooks: {} };
  const document = { querySelector: () => sandbox.input };
  const sandbox = { input: null };
  new Function("window", "document", "Event", "DataTransfer", fs.readFileSync(SOURCE, "utf8"))(window, document, Event, DataTransfer);
  return { Hook: window.PhoenixKitHooks.UploadManager, UploadQueue: window.PhoenixKitUploadManager.UploadQueue, sandbox };
}

const { Hook, UploadQueue, sandbox } = load();
// Each call is a new File object, as each pick from the chooser is.
const file = (name, size = 10, lastModified = 1) => ({ name, size, lastModified });

// A manager whose sync feeds what the queue lets go, as the real one does.
function manager() {
  const ctx = Object.create(Hook);
  ctx.el = { dataset: { uploadRef: "phx-ref" } };
  ctx.queue = new UploadQueue({ cap: 2, resumable: false });
  ctx.leftovers = [];
  ctx.sync = () => {
    const feed = ctx.queue.next(Date.now());
    if (feed.length) ctx._feed(feed);
  };
  return ctx;
}

// The upload's input. Clearing its value empties its files, as in a browser.
// `multiple`: LiveView takes the files of a feed into its own state and leaves
// the input empty; a single-file input keeps them.
function fileInput(ctx, { multiple = false } = {}) {
  const input = {
    tagName: "INPUT", type: "file", multiple, files: [], passed: [],
    getAttribute: (n) => (n === "data-phx-upload-ref" ? "phx-ref" : null),
    set value(v) { if (v === "") this.files = []; },
    get value() { return this.files.length ? "C:\\fakepath\\" + this.files[0].name : ""; },
    dispatchEvent(ev) {
      const e = Object.assign(ev, { target: this, stopped: false, stopImmediatePropagation() { this.stopped = true; } });
      ctx._onPick(e);
      if (!e.stopped) {
        this.passed.push([e.type, this.files.map((f) => f.name)]);
        if (this.multiple && e.__pkUploadManagerFeed) this.files = [];
      }
      return !e.stopped;
    }
  };
  sandbox.input = input;
  return input;
}

// What the browser does after a pick from the chooser.
function choose(input, files) {
  input.files = files;
  input.dispatchEvent(new Event("input", { bubbles: true }));
  input.dispatchEvent(new Event("change", { bubbles: true }));
}

test("a single-file input: one pick from the chooser is queued once", () => {
  const ctx = manager();
  const input = fileInput(ctx);
  choose(input, [file("a.txt")]);

  assert.deepStrictEqual(ctx.queue.items.map((it) => it.name), ["a.txt"]);
  // LiveView gets the feed, and the chooser's `change` with the same file
  // (its twin, which it skips): nothing is lost on the way.
  assert.deepStrictEqual(input.passed, [["input", ["a.txt"]], ["change", ["a.txt"]]]);
});

test("a single-file input: picking the same file again is a new pick", () => {
  const ctx = manager();
  const input = fileInput(ctx);
  choose(input, [file("a.txt")]);
  ctx.queue.items[0].state = "done";
  // LiveView clears the input once the entry is consumed or cancelled; only then does the
  // chooser deliver the same file again (as new File objects).
  input.files = [];
  choose(input, [file("a.txt")]);

  assert.strictEqual(ctx.queue.items.length, 2);
});

test("an event holding a fed file and a new one is taken", () => {
  const ctx = manager();
  const input = fileInput(ctx, { multiple: true });
  const a = file("a.txt");
  choose(input, [a]);
  input.files = [a, file("b.txt")];
  input.dispatchEvent(new Event("input", { bubbles: true }));

  assert.deepStrictEqual(ctx.queue.items.map((it) => it.name), ["a.txt", "a.txt", "b.txt"]);
});

test("a single-file input: a pick while the queue cannot feed is queued once and fed later", () => {
  const ctx = manager();
  const input = fileInput(ctx);
  const next = ctx.queue.next;
  ctx.queue.next = () => [];
  choose(input, [file("a.txt")]);
  assert.strictEqual(ctx.queue.items.length, 1);
  // The cleared input's `change` carries nothing and is left to LiveView.
  assert.deepStrictEqual(input.passed, [["change", []]]);

  ctx.queue.next = next;
  ctx.sync();
  assert.strictEqual(ctx.queue.items.length, 1);
  assert.deepStrictEqual(input.passed, [["change", []], ["input", ["a.txt"]]]);
});

test("a multiple input: a pick from the chooser is queued once, as before", () => {
  const ctx = manager();
  const input = fileInput(ctx, { multiple: true });
  choose(input, [file("a.txt"), file("b.txt")]);

  assert.deepStrictEqual(ctx.queue.items.map((it) => it.name), ["a.txt", "b.txt"]);
});

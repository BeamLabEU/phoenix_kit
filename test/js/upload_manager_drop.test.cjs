// A drop on the upload manager's drop zone. LiveView keeps the files of a drop
// on a `multiple` input to itself and leaves the input empty, so the `input`
// event that follows carried nothing for the manager to take and the drop was
// lost. The manager stops a drop on its own zone before LiveView tracks it and
// puts the files in the input, so they take the same path as a pick.
//
//   node --test test/js/upload_manager_drop.test.cjs

const fs = require("fs");
const path = require("path");
const assert = require("node:assert");
const { test } = require("node:test");

const SOURCE = path.join(
  __dirname, "..", "..", "priv", "static", "assets", "phoenix_kit_upload_manager.js"
);

function Event(type, init) { this.type = type; this.bubbles = !!(init && init.bubbles); }
// As in a browser: a DataTransfer made by script holds no files.
function DataTransfer() { this.files = []; }
function DragEvent(type, init) { Event.call(this, type, init); this.dataTransfer = init && init.dataTransfer; }

function load({ withDataTransfer = true } = {}) {
  const window = { PhoenixKitHooks: {} };
  const document = { querySelector: () => sandbox.input };
  const sandbox = { input: null };
  const DT = withDataTransfer ? DataTransfer : function () { throw new TypeError("Illegal constructor"); };
  new Function("window", "document", "Event", "DragEvent", "DataTransfer", fs.readFileSync(SOURCE, "utf8"))(window, document, Event, DragEvent, DT);
  return { Hook: window.PhoenixKitHooks.UploadManager, UploadQueue: window.PhoenixKitUploadManager.UploadQueue, sandbox };
}

const { Hook, UploadQueue, sandbox } = load();
const file = (name, size = 10, lastModified = 1) => ({ name, size, lastModified });
const fileKey = (f) => [f.name, f.size, f.lastModified].join("|");

function manager({ ref = "phx-ref" } = {}) {
  const ctx = Object.create(Hook);
  ctx.el = { dataset: { uploadRef: ref } };
  ctx.queue = new UploadQueue({ cap: 2, resumable: false });
  ctx.leftovers = [];
  ctx.synced = 0;
  ctx.sync = () => { ctx.synced++; };
  return ctx;
}

// The upload's file input. What it dispatches is handed to the manager's pick
// handler, as the capture listener on the scope would.
function fileInput(ctx, { disabled = false, ref = "phx-ref" } = {}) {
  const input = {
    nodeType: 1, tagName: "INPUT", type: "file", files: [], value: "", disabled, dispatched: [],
    getAttribute: (n) => (n === "data-phx-upload-ref" ? ref : null),
    dispatchEvent(ev) {
      this.dispatched.push(ev.type);
      const e = Object.assign(ev, { target: this, stopped: false, stopImmediatePropagation() { this.stopped = true; } });
      ctx._onPick(e);
      return !e.stopped;
    }
  };
  sandbox.input = input;
  return input;
}

// A drop zone carrying `attr` = `ref`, a label inside it, and a text node in the label.
function zone(ref, attr = "phx-drop-target") {
  const z = {
    nodeType: 1, dispatched: [],
    getAttribute: (n) => (n === attr ? ref : null),
    dispatchEvent(ev) { this.dispatched.push([ev.type, ev.bubbles, ev.dataTransfer]); return true; }
  };
  const label = { nodeType: 1, closest: (sel) => (sel.includes(attr) ? z : null) };
  const text = { nodeType: 3, parentElement: label };
  return { z, label, text };
}

function drop(ctx, target, files) {
  const ev = {
    target,
    dataTransfer: files === undefined ? undefined : { files },
    prevented: false,
    stopped: false,
    preventDefault() { this.prevented = true; },
    stopImmediatePropagation() { this.stopped = true; }
  };
  ctx._onDrop(ev);
  return ev;
}

test("files dropped on the manager's own zone go into its input and are queued like a pick", () => {
  const ctx = manager();
  const input = fileInput(ctx);
  const { label } = zone("phx-ref");
  const files = [file("a.png"), file("b.png")];
  const ev = drop(ctx, label, files);
  assert.ok(ev.prevented, "the browser does not open the file");
  assert.ok(ev.stopped, "LiveView's own drop handler does not track the files a second time");
  assert.deepStrictEqual(input.dispatched, ["input"], "the files arrive through the input, as a pick's do");
  assert.deepStrictEqual(ctx.queue.items.map((i) => i.file.name), ["a.png", "b.png"]);
  assert.strictEqual(input.value, "", "the pick handler cleared the input");
});

test("LiveView gets an empty drop on the zone, to end the drag and take off its highlight", () => {
  const ctx = manager();
  fileInput(ctx);
  const { z, label } = zone("phx-ref");
  drop(ctx, label, [file("a.png")]);
  assert.strictEqual(z.dispatched.length, 1);
  const [type, bubbles, dt] = z.dispatched[0];
  assert.deepStrictEqual([type, bubbles], ["drop", true], "it bubbles up to LiveView's window handler");
  assert.ok(dt && dt.files.length === 0, "a DragEvent whose DataTransfer holds no files");
  // That drop comes back to this handler on its way up, and is left alone.
  const again = drop(ctx, label, undefined);
  assert.ok(!again.prevented && !again.stopped);
  assert.strictEqual(ctx.queue.items.length, 1);
});

test("a drop whose target is a text node in the zone is the zone's", () => {
  const ctx = manager();
  fileInput(ctx);
  const { text } = zone("phx-ref");
  drop(ctx, text, [file("a.png")]);
  assert.strictEqual(ctx.queue.items.length, 1);
});

test("a zone marked with data-phx-drop-target is the manager's too", () => {
  const ctx = manager();
  fileInput(ctx);
  const { label } = zone("phx-ref", "data-phx-drop-target");
  drop(ctx, label, [file("a.png")]);
  assert.strictEqual(ctx.queue.items.length, 1);
});

test("a drop on another upload's zone, outside any zone or without files is left alone", () => {
  const ctx = manager();
  const input = fileInput(ctx);
  const cases = [
    [zone("phx-other").label, [file("a.png")]],
    [{ nodeType: 1, closest: () => null }, [file("a.png")]],
    [zone("phx-ref").label, []],
    [zone("phx-ref").label, undefined]
  ];
  for (const [target, files] of cases) {
    const ev = drop(ctx, target, files);
    assert.ok(!ev.prevented && !ev.stopped, "LiveView handles it as before");
  }
  assert.deepStrictEqual(input.dispatched, []);
  assert.strictEqual(ctx.queue.items.length, 0);
});

test("a drop on a disabled input, or with no input on the page, is left alone", () => {
  const ctx = manager();
  const input = fileInput(ctx, { disabled: true });
  const { label } = zone("phx-ref");
  let ev = drop(ctx, label, [file("a.png")]);
  assert.ok(!ev.prevented && !ev.stopped);
  sandbox.input = null;
  ev = drop(ctx, label, [file("a.png")]);
  assert.ok(!ev.prevented && !ev.stopped);
  assert.deepStrictEqual(input.dispatched, []);
  assert.strictEqual(ctx.queue.items.length, 0);
});

test("an input event with no files is left to LiveView, which may hold files handed past the input", () => {
  const ctx = manager();
  const input = fileInput(ctx);
  const ev = { type: "input", target: input, stopped: false, stopImmediatePropagation() { this.stopped = true; } };
  ctx._onPick(ev);
  assert.ok(!ev.stopped, "LiveView's phx-change still runs and uploads what it tracked");
  assert.strictEqual(ctx.queue.items.length, 0);
});

test("a dropped file that was remembered as unfinished is no longer offered back", () => {
  const ctx = manager();
  fileInput(ctx);
  ctx.leftovers = [{ name: "a.png", key: fileKey(file("a.png")) }, { name: "b.png", key: fileKey(file("b.png")) }];
  const { label } = zone("phx-ref");
  drop(ctx, label, [file("a.png")]);
  assert.deepStrictEqual(ctx.leftovers.map((f) => f.name), ["b.png"]);
});

test("where a DataTransfer cannot be made, a plain bubbling drop stands in", () => {
  const { Hook: H, UploadQueue: Q, sandbox: sb } = load({ withDataTransfer: false });
  const ctx = Object.create(H);
  ctx.el = { dataset: { uploadRef: "phx-ref" } };
  ctx.queue = new Q({ cap: 2, resumable: false });
  ctx.leftovers = [];
  ctx.sync = () => {};
  const input = fileInput(ctx);
  sb.input = input;
  const { z, label } = zone("phx-ref");
  drop(ctx, label, [file("a.png")]);
  assert.deepStrictEqual(z.dispatched, [["drop", true, undefined]]);
  assert.strictEqual(ctx.queue.items.length, 1);
});

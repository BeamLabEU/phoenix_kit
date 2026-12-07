// A drop on the upload manager's drop zone. LiveView keeps the files of a drop
// on a `multiple` input to itself and leaves the input empty, so the `input`
// event that follows carries nothing for the manager to take: the manager
// takes the files off the drop itself, and only a drop on its own zone.
//
//   node --test test/js/upload_manager_drop.test.cjs

const fs = require("fs");
const path = require("path");
const assert = require("node:assert");
const { test } = require("node:test");

const SOURCE = path.join(
  __dirname, "..", "..", "priv", "static", "assets", "phoenix_kit_upload_manager.js"
);

function load() {
  const window = { PhoenixKitHooks: {} };
  new Function("window", "document", fs.readFileSync(SOURCE, "utf8"))(window, {});
  return { Hook: window.PhoenixKitHooks.UploadManager, UploadQueue: window.PhoenixKitUploadManager.UploadQueue };
}

const { Hook, UploadQueue } = load();
// The key the manager files a picked or remembered file under (name, size, date).
const fileKey = (f) => [f.name, f.size, f.lastModified].join("|");
const file = (name, size = 10, lastModified = 1) => ({ name, size, lastModified });

function manager({ ref = "phx-ref" } = {}) {
  const ctx = Object.create(Hook);
  ctx.el = { dataset: { uploadRef: ref } };
  ctx.queue = new UploadQueue({ cap: 2, resumable: false });
  ctx.leftovers = [];
  ctx.synced = 0;
  ctx.sync = () => { ctx.synced++; };
  return ctx;
}

// A drop zone carrying `attr` = `ref`, and an element inside it the drop lands on.
function zone(ref, attr = "phx-drop-target") {
  const classes = new Set(["phx-drop-target-active"]);
  const z = {
    classes,
    classList: { remove: (c) => classes.delete(c) },
    getAttribute: (n) => (n === attr ? ref : null)
  };
  const inner = { closest: (sel) => (sel.includes(attr) ? z : null) };
  return { z, inner };
}

function drop(ctx, target, files) {
  const ev = {
    target,
    dataTransfer: files === undefined ? undefined : { files },
    prevented: false,
    stopped: false,
    preventDefault() { this.prevented = true; },
    stopPropagation() { this.stopped = true; }
  };
  ctx._onDrop(ev);
  return ev;
}

test("files dropped on the manager's own zone are queued, and LiveView does not see the drop", () => {
  const ctx = manager();
  const { z, inner } = zone("phx-ref");
  const ev = drop(ctx, inner, [file("a.png"), file("b.png")]);
  assert.deepStrictEqual(ctx.queue.items.map((i) => i.file.name), ["a.png", "b.png"]);
  assert.ok(ev.prevented, "the browser does not open the file");
  assert.ok(ev.stopped, "LiveView's own drop handler does not track the files a second time");
  assert.strictEqual(ctx.synced, 1);
  assert.ok(!z.classes.has("phx-drop-target-active"), "the zone no longer looks like a drop is on it");
});

test("a zone marked with data-phx-drop-target is the manager's too", () => {
  const ctx = manager();
  const { inner } = zone("phx-ref", "data-phx-drop-target");
  drop(ctx, inner, [file("a.png")]);
  assert.strictEqual(ctx.queue.items.length, 1);
});

test("a drop on another upload's zone is left alone", () => {
  const ctx = manager();
  const { inner } = zone("phx-other");
  const ev = drop(ctx, inner, [file("a.png")]);
  assert.strictEqual(ctx.queue.items.length, 0);
  assert.ok(!ev.prevented && !ev.stopped, "LiveView handles it as before");
});

test("a drop outside any zone is left alone", () => {
  const ctx = manager();
  const ev = drop(ctx, { closest: () => null }, [file("a.png")]);
  assert.strictEqual(ctx.queue.items.length, 0);
  assert.ok(!ev.prevented && !ev.stopped);
});

test("a drop without files (text, a link) is left alone", () => {
  const ctx = manager();
  const { inner } = zone("phx-ref");
  for (const files of [[], undefined]) {
    const ev = drop(ctx, inner, files);
    assert.ok(!ev.prevented && !ev.stopped);
  }
  assert.strictEqual(ctx.queue.items.length, 0);
});

test("a dropped file that was remembered as unfinished is no longer offered back", () => {
  const ctx = manager();
  const key = (f) => fileKey(f);
  ctx.leftovers = [{ name: "a.png", key: key(file("a.png")) }, { name: "b.png", key: key(file("b.png")) }];
  const { inner } = zone("phx-ref");
  drop(ctx, inner, [file("a.png")]);
  assert.deepStrictEqual(ctx.leftovers.map((f) => f.name), ["b.png"]);
});

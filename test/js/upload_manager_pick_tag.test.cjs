// A file input may carry `data-pk-upload-tag`: what was in force when a file
// was picked (the media picker's type filter). The manager hands files over
// later, a few at a time, so each file takes the tag along and LiveView reads
// it from `file.meta()`.
//
//   node --test test/js/upload_manager_pick_tag.test.cjs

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

const window = { PhoenixKitHooks: {} };
const sandbox = { input: null };
const document = { querySelector: () => sandbox.input };
new Function("window", "document", "Event", "DataTransfer", fs.readFileSync(SOURCE, "utf8"))(
  window, document, Event, DataTransfer
);
const Hook = window.PhoenixKitHooks.UploadManager;
const { UploadQueue } = window.PhoenixKitUploadManager;

const file = (name) => ({ name, size: 10, lastModified: 1 });

function setup(tag) {
  const input = {
    tag, files: [],
    getAttribute(name) {
      if (name === "data-phx-upload-ref") return "phx-ref";
      return name === "data-pk-upload-tag" ? this.tag : null;
    },
    dispatchEvent() { return true; }
  };
  sandbox.input = input;
  const ctx = Object.create(Hook);
  ctx.el = { dataset: { uploadRef: "phx-ref" } };
  ctx.queue = new UploadQueue({ cap: 1, resumable: false });
  ctx.leftovers = [];
  ctx.sync = () => {};
  // A pick: the input holds the files and the manager takes them off it.
  const pick = (...files) => {
    Object.assign(input, { tagName: "INPUT", type: "file", value: "", files });
    ctx._onPick({ target: input, stopImmediatePropagation() {} });
  };
  return { ctx, input, pick };
}

const meta = (f) => (typeof f.meta === "function" ? f.meta() : undefined);

test("a file handed over later carries the tag it was picked under", () => {
  const { ctx, input, pick } = setup("image");
  pick(file("a.png"), file("b.png"));
  input.tag = "video";
  pick(file("c.mp4"));

  assert.strictEqual(ctx.queue.items.length, 3);
  for (const item of ctx.queue.items) {
    ctx._feed([item]);
    assert.strictEqual(input.files.length, 1);
    assert.deepStrictEqual(meta(input.files[0]), { pk_type: item.name === "c.mp4" ? "video" : "image" });
  }
});

test("a file sent again keeps its tag", () => {
  const { ctx, input, pick } = setup("audio");
  pick(file("a.mp3"));
  const item = ctx.queue.items[0];
  ctx.queue.fileToFeed = () => file("a.mp3");
  input.tag = "all";
  ctx._feed([item]);

  assert.deepStrictEqual(meta(input.files[0]), { pk_type: "audio" });
});

test("an input without a tag leaves the file as it is", () => {
  const { ctx, input, pick } = setup(null);
  pick(file("a.png"));
  ctx._feed([ctx.queue.items[0]]);

  assert.strictEqual(input.files[0].meta, undefined);
});

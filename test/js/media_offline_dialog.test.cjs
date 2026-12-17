// The "Make available offline" dialog's note ("On this device since …") is
// filled by the MediaOffline hook, whose MutationObserver over the browser
// calls `dialog()` on every change of the DOM below it. Writing the same
// text again replaces the note's text node, a change the observer sees: the
// page froze in an endless loop with the dialog open for a kept folder.
//
//   node --test test/js/media_offline_dialog.test.cjs

const fs = require("fs");
const path = require("path");
const assert = require("node:assert");
const { test } = require("node:test");

const src = fs.readFileSync(
  path.join(__dirname, "..", "..", "priv", "static", "assets", "phoenix_kit_admin.js"),
  "utf8"
);

function hook() {
  const start = src.indexOf("window.PhoenixKitAdminHooks.MediaOffline = {");
  assert.ok(start !== -1, "could not find the MediaOffline hook");
  let i = src.indexOf("{", start), depth = 0;
  for (; i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}" && --depth === 0) break;
  }
  return new Function("return " + src.slice(src.indexOf("{", start), i + 1))();
}

function classes() {
  const set = new Set(["hidden"]);
  return { add: (c) => set.add(c), remove: (c) => set.delete(c), contains: (c) => set.has(c) };
}

// A note whose text writes are counted: each one is a childList mutation.
function page() {
  let text = "";
  const note = {
    writes: 0,
    classList: classes(),
    getAttribute: () => "media-folder:a media-folder:a:tree",
    get textContent() { return text; },
    set textContent(v) { this.writes++; text = v; }
  };
  const btn = { classList: classes() };
  const root = {
    querySelector: (sel) => (sel === "[data-pk-offline-kept]" ? note : sel === "[data-pk-offline-remove]" ? btn : null)
  };
  return { note, btn, root };
}

test("a kept folder's note is written once, and again only when it changes", () => {
  const h = Object.assign(hook(), {});
  const { note, btn, root } = page();
  h.root = root;
  h.el = { getAttribute: (k) => (k === "data-t-kept" ? "On this device since %{when}." : null) };
  h.packs = { "media-folder:a": { savedAt: Date.UTC(2026, 11, 17) } };

  h.dialog();
  assert.strictEqual(note.writes, 1);
  assert.match(note.textContent, /^On this device since /);
  assert.ok(!note.classList.contains("hidden") && !btn.classList.contains("hidden"));

  // What the observer does after that write: nothing more is written.
  for (let n = 0; n < 5; n++) h.dialog();
  assert.strictEqual(note.writes, 1, "a repeated dialog() must not write the same text");

  h.packs["media-folder:a:tree"] = { savedAt: Date.UTC(2026, 11, 18) };
  h.dialog();
  assert.strictEqual(note.writes, 2, "a newer copy changes the note");
});

test("a folder this device does not keep: the note and Remove stay hidden, nothing written", () => {
  const h = hook();
  const { note, btn, root } = page();
  h.root = root;
  h.el = { getAttribute: () => null };
  h.packs = {};
  h.dialog();
  assert.strictEqual(note.writes, 0);
  assert.ok(note.classList.contains("hidden") && btn.classList.contains("hidden"));
});

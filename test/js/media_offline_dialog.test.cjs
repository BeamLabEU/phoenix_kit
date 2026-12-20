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

// ── what a download keeps: every view, every page, and only a usable pack ──
//
// `views()` fetches each picture's viewer and every page of each folder as the
// server renders them; `download()` marks the pack complete only once the
// offline worker says it kept the page (PhoenixKitOffline.packs' `confirm`).

const ID = "mb";

// Just enough of DOMParser: the element with an id is the whole answer, and
// the pagination buttons are read from `phx-value-page="n"`.
class FakeParser {
  parseFromString(html) {
    return {
      getElementById(id) {
        if (!html.includes('id="' + id + '"')) return null;
        const pages = [...html.matchAll(/phx-value-page="(\d+)"/g)].map((m) => m[1]);
        return {
          outerHTML: html,
          querySelectorAll: () => pages.map((n) => ({ getAttribute: () => n }))
        };
      }
    };
  }
}

function withPage(opts, fn) {
  const saved = { window: global.window, document: global.document, DOMParser: global.DOMParser, fetch: global.fetch };
  const fetched = [];
  global.window = { location: { href: "https://site.test/admin/media?folder=F0" } };
  global.document = {
    getElementById: (id) => (id === ID + "-pagination-per-page" && opts.auto
      ? { getAttribute: (k) => ({ "data-auto": "true", "data-per-page": String(opts.auto) })[k] }
      : null)
  };
  global.DOMParser = FakeParser;
  global.fetch = (url) => {
    fetched.push(url);
    const body = opts.respond(new URL(url));
    return Promise.resolve(body == null ? { ok: false, text: () => Promise.resolve("") } : { ok: true, text: () => Promise.resolve(body) });
  };
  const restore = () => Object.assign(global, saved);
  return Promise.resolve().then(() => fn(fetched)).finally(restore);
}

function viewsHook() {
  const h = hook();
  h.el = { id: ID + "-offline", getAttribute: (k) => (k === "data-t-not-ready" ? "“%{name}” is not ready" : null) };
  h.busy = "pack";
  h.show = () => {};
  return h;
}

test("views(): every page of a folder, at the page size on screen", () =>
  withPage({
    auto: 25,
    respond: (u) => {
      if (u.searchParams.get("file")) return '<div id="mb-viewer-modal">v</div>';
      const n = u.searchParams.get("page") || "1";
      return '<div id="mb">page ' + n + ' <b phx-value-page="1"></b><b phx-value-page="3"></b></div>';
    }
  }, (fetched) =>
    viewsHook().views({ id: "pack", folders: ["F0"], photos: [{ uuid: "P1", folder: "F0" }] }, "F").then((out) => {
      const pages = out.filter((i) => i.kind === "folder").map((i) => i.page).sort();
      assert.deepEqual(pages, [1, 2, 3]);
      assert.equal(out.filter((i) => i.kind === "photo").length, 1);
      const folderUrls = fetched.filter((u) => !u.includes("file=")).map((u) => new URL(u));
      assert.ok(folderUrls.every((u) => u.searchParams.get("per_page") === "25"), "the size on screen");
    })));

test("views(): a picture or a page that did not come back is reported, not left out", () =>
  withPage({
    respond: (u) => (u.searchParams.get("file") === "P2" ? null : u.searchParams.get("file") ? '<div id="mb-viewer-modal">v</div>' : '<div id="mb">x</div>')
  }, () =>
    viewsHook().views({ id: "pack", folders: ["F0"], photos: [{ uuid: "P1", folder: "F0" }, { uuid: "P2", folder: "F0" }] }, "F").then((out) => {
      assert.deepEqual(out, { missing: 1 });
    })));

test("views(): a page without the browser on it counts as missing too", () =>
  withPage({ respond: () => "<p>signed out</p>" }, () =>
    viewsHook().views({ id: "pack", folders: ["F0"], photos: [] }, "F").then((out) => {
      assert.deepEqual(out, { missing: 1 });
    })));

function downloadWith(keep) {
  const h = viewsHook();
  h.el.getAttribute = (k) => ({ "data-t-not-ready": "not ready %{name}", "data-t-done": "done %{name}", "data-t-unverified": "unchecked %{name}", "data-t-reload": "reload first" })[k] || null;
  const o = {
    packs: {
      download: (b, opts) => Promise.resolve(opts.confirm()).then((ok) => (ok ? { ok: true } : { ok: false, reason: "not_ready" }))
    },
    worker: keep === undefined ? undefined : { keepPage: () => Promise.resolve(keep) }
  };
  const saved = global.window;
  global.window = { dispatchEvent() {} };
  return h.download(o, { id: "pack" }, "Basement").finally(() => { global.window = saved; });
}

test("download(): complete only once the worker kept the page and all it needs", async () => {
  assert.deepEqual(await downloadWith({ kept: 4, failed: 0, reason: null }), { msg: "done Basement", kind: "success" });
  assert.deepEqual(await downloadWith({ kept: 3, failed: 1, reason: null }), { msg: "not ready Basement" });
  assert.deepEqual(await downloadWith({ kept: 0, failed: 0, reason: "signed_out" }), { msg: "not ready Basement" });
  assert.deepEqual(await downloadWith({ kept: 0, failed: 1, reason: "reload" }), { msg: "reload first" });
  assert.deepEqual(await downloadWith(null), { msg: "not ready Basement" }, "no worker answered");
  assert.deepEqual(await downloadWith(undefined), { msg: "not ready Basement" }, "no worker at all");
  // Codex, 3.13.0 verification: a script kept from an origin with no CORS
  // headers (opaque: maybe a 404) made the folder ready.
  assert.deepEqual(await downloadWith({ kept: 3, failed: 0, unverified: 1, reason: null }), { msg: "unchecked Basement" });
});

// Codex, 3.13.0 verification: a listing of 201 pages kept 200 of them and
// was called ready; page 201 offline left page one open.
test("views(): a folder with more pages than a pack keeps is refused, not cut short", () =>
  withPage({
    respond: (u) => (u.searchParams.get("file")
      ? '<div id="mb-viewer-modal">v</div>'
      : '<div id="mb"><b phx-value-page="1"></b><b phx-value-page="201"></b></div>')
  }, (fetched) =>
    viewsHook().views({ id: "pack", folders: ["F0"], photos: [{ uuid: "P1", folder: "F0" }] }, "F").then((out) => {
      assert.deepEqual(out, { tooManyPages: 201, max: 200 });
      assert.ok(fetched.every((u) => !new URL(u).searchParams.get("page")), "no page past the first was fetched");
    })));

test("views(): exactly the limit is kept whole", () =>
  withPage({
    respond: (u) => (u.searchParams.get("file")
      ? '<div id="mb-viewer-modal">v</div>'
      : '<div id="mb"><b phx-value-page="1"></b><b phx-value-page="200"></b></div>')
  }, () =>
    viewsHook().views({ id: "pack", folders: ["F0"], photos: [] }, "F").then((out) => {
      assert.equal(out.filter((i) => i.kind === "folder").length, 200);
    })));

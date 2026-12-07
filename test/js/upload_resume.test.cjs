// UploadResume: picked files are kept in the browser (IndexedDB) until the
// server says it has the bytes, so a transfer cut short by a refresh, a
// closed tab or a dropped connection can be resumed instead of lost.
//
// What has to hold between this hook and the server:
//   - the file key is the same three fields the server's `client_key/1`
//     reads off an upload entry (name | size | lastModified);
//   - the three pushed events, and the one reported back, use the names the
//     server pushes and handles;
//   - a reconnect counts this tab's in-flight files as leftovers (upload
//     channels die with the socket), and stale records from other tabs are
//     never mistaken for this tab's live ones;
//   - the server answers a report with the keys to send again (`auto`), and
//     the hook sends exactly those, once, flagged for the upload manager.
//
//   node --test test/js/upload_resume.test.cjs

const fs = require("fs");
const path = require("path");
const assert = require("node:assert");
const { test } = require("node:test");
const mediaBrowserDir = path.join(__dirname, "..", "..", "lib", "phoenix_kit_web", "components", "media_browser");
// The browser is split across modules (media_browser.ex, and its view,
// sections and helpers under media_browser/): read them all.
function mediaBrowserSource(ext) {
  const files = fs.readdirSync(mediaBrowserDir).filter((f) => f.endsWith(ext)).map((f) => path.join(mediaBrowserDir, f));
  if (ext === ".ex") files.unshift(path.join(mediaBrowserDir, "..", "media_browser.ex"));
  return files.map((f) => fs.readFileSync(f, "utf8")).join("\n");
}

const root = path.join(__dirname, "..", "..");
const src = fs.readFileSync(path.join(root, "priv", "static", "assets", "phoenix_kit_admin.js"), "utf8");
const server = mediaBrowserSource(".ex");

function section() {
  const start = src.indexOf("// UploadResume — keep picked files until the server has them");
  const end = src.indexOf("// FolderDropUpload Hook");
  assert.ok(start !== -1 && end > start, "could not find the UploadResume section");
  return src.slice(start, end);
}

const hook = section();

function sliceFn(name) {
  const start = hook.indexOf("function " + name + "(");
  assert.ok(start !== -1, "could not find " + name);
  let i = hook.indexOf("{", start);
  let depth = 0;
  for (; i < hook.length; i++) {
    if (hook[i] === "{") depth++;
    else if (hook[i] === "}" && --depth === 0) return hook.slice(start, i + 1);
  }
  throw new Error("unclosed " + name);
}

test("the file key matches the server's client_key/1 field for field", () => {
  const key = new Function(sliceFn("uploadStashKey") + "\nreturn uploadStashKey;")();
  assert.strictEqual(key({ name: "a b.png", size: 1234, lastModified: 1700000000000 }),
    "a b.png|1234|1700000000000");
  assert.match(server,
    /def client_key\(entry\),\s*do: "#\{entry\.client_name\}\|#\{entry\.client_size\}\|#\{entry\.client_last_modified\}"/,
    "the server builds its key from the same three fields, in the same order");
});

test("every event the server pushes is one the hook handles, and vice versa", () => {
  for (const ev of ["phoenix_kit:upload-received", "phoenix_kit:upload-discard", "phoenix_kit:upload-resume"]) {
    assert.ok(hook.includes(`this.handleEvent("${ev}"`), `the hook handles ${ev}`);
    assert.ok(server.includes(`"${ev}"`), `the server pushes ${ev}`);
  }
  assert.ok(hook.includes('"upload_resume_available"'), "the hook reports leftovers");
  assert.ok(server.includes('def handle_event("upload_resume_available"'),
    "and the component handles the report");
});

test("files are captured before LiveView reads (and the drop hook replaces) them", () => {
  assert.match(hook, /addEventListener\("input", this\._onPick, true\)/,
    "capture phase on the browser root");
  assert.match(hook, /input\.hasAttribute\("data-phx-upload-ref"\)/,
    "only LiveView upload inputs — never some other file field on the page");
});

test("a reconnect turns this tab's in-flight files into leftovers", () => {
  assert.match(hook, /reconnected\(\) \{[\s\S]*?this\._reportLeftovers\(true\);/);
  const report = hook.slice(hook.indexOf("_reportLeftovers(mine, held) {"));
  assert.match(report, /row\.tab === self\._tab && !self\._fed\[row\.key\]/,
    "after a reconnect: this tab's own records");
  assert.match(report, /if \(now - row\.touched > UPLOAD_STASH_STALE_MS\) return true;/,
    "otherwise: only other page loads' records nobody has touched lately");
});

test("a huge file keeps its name but not its bytes", () => {
  assert.match(hook, /var keep = file\.size <= UPLOAD_STASH_MAX_BYTES;/);
  assert.match(hook, /blob: keep \? file : null/);
  assert.match(hook, /blob: !!row\.blob/, "the server is told which leftovers can be resumed");
});

test("resume feeds files back through the input the way a drop does", () => {
  const resume = hook.slice(hook.indexOf("_resume(keys, auto) {"));
  assert.match(resume, /new File\(\[row\.blob\], row\.name, \{ type: row\.type, lastModified: row\.lastModified \}\)/,
    "same name and lastModified, so the re-sent file has the same key");
  assert.match(resume, /input\.files = dt\.files;\s*var ev = new Event\("input", \{ bubbles: true \}\);\s*ev\.__pkUploadResume = true;\s*input\.dispatchEvent\(ev\);/);
});

// ---------------------------------------------------------------------------
// The hook run for real, against a fake store and a fake clock.
// ---------------------------------------------------------------------------

function runHook({ rows, pathname = "/admin/media", search = "", user = "u1", browser, picker, locks }) {
  let clock = 1_000_000;
  const timers = [];
  const store = { rows: rows || [], deleted: [], put: [] };
  const win = {
    PhoenixKitAdminHooks: {},
    location: { pathname, search },
    addEventListener() {},
  };
  const code = hook
    .replace("function uploadStashAll()", "function uploadStashAllOrig()")
    .replace("function uploadStashRun(", "function uploadStashRunOrig(") +
    `
    function uploadStashAll() { return Promise.resolve(store.rows.slice()); }
    function uploadStashRun(mode, fn) {
      return Promise.resolve(fn({
        put: (r) => { store.put.push(r); store.rows.push(r); },
        delete: (id) => { store.deleted.push(id); },
        get: () => ({}),
      }));
    }
    return window.PhoenixKitAdminHooks.UploadResume;`;
  const Hook = new Function("window", "store", "Date", "setTimeout", "clearTimeout",
    "setInterval", "clearInterval", "document", "navigator", code)(
    win, store, { now: () => clock },
    (fn, ms) => { const t = { fn, ms, at: clock + ms }; timers.push(t); return t; },
    (t) => { if (t) t.cleared = true; },
    () => ({}), () => {}, {}, locks ? { locks } : {});
  const pushed = [];
  const ctx = Object.assign(Object.create(Hook), {
    el: { dataset: Object.assign({ user }, picker ? { browser, picker: "true" } : {}), parentElement: { addEventListener() {}, removeEventListener() {} } },
    handleEvent() {},
    pushEventTo: (_el, name, payload) => pushed.push({ name, payload }),
  });
  ctx._tab = "this-tab";
  ctx._user = user;
  ctx._browser = picker ? browser : "";
  ctx._picker = !!picker;
  ctx._scopes = {};
  ctx._live = {};
  ctx._fed = {};
  ctx._forgotten = {};
  ctx._held = {};
  ctx._lockLooks = 0;
  ctx._destroyed = false;
  ctx._writing = 0;
  ctx._lookAfterWrite = false;
  return { ctx, win, store, timers, pushed, tick: (ms) => { clock += ms; }, now: () => clock };
}

const settle = () => new Promise((r) => setImmediate(r));

test("a quick refresh: a fresh record of the last page load is looked for again once it has gone stale", async () => {
  const h = runHook({});
  const scope = h.ctx._scopeNow();
  h.store.rows.push({ id: scope + "\0k", key: "k", scope, name: "a.jpg", size: 1,
                      blob: {}, tab: "old-tab", touched: h.now() - 1000 });

  h.ctx._reportLeftovers(false);
  await settle();
  assert.deepStrictEqual(h.pushed, [], "still fresh: the old page may be uploading it");
  const timer = h.timers.find((t) => !t.cleared && t.ms > 10000 && t.ms < 20000);
  assert.ok(timer, "…but a second look is scheduled for when it would be stale");

  h.tick(timer.ms);
  timer.fn();
  await settle();
  assert.strictEqual(h.pushed.length, 1, "nobody touched it since: it is a leftover");
  assert.strictEqual(h.pushed[0].name, "upload_resume_available");
  assert.strictEqual(h.pushed[0].payload.items[0].key, "k");
});

test("a library switch moves where new picks are stashed, not where old ones are acknowledged", async () => {
  const h = runHook({ pathname: "/admin/media/my/private" });
  const file = (name) => ({ name, size: 5, lastModified: 7, type: "image/png" });

  h.ctx._stash([file("one.png")]);
  const first = h.store.put[0].scope;
  assert.match(first, /^\/admin\/media\/my\/private\0/);

  // The same LiveView is patched to another library.
  h.win.location.pathname = "/admin/media";
  h.ctx._stash([file("two.png")]);
  const second = h.store.put[1].scope;
  assert.match(second, /^\/admin\/media\0/);
  assert.notStrictEqual(first, second, "picks after the switch belong to the new library");

  h.ctx._forget(["one.png|5|7"]);
  await settle();
  assert.deepStrictEqual(h.store.deleted, [first + "\0one.png|5|7"],
    "the acknowledgement names the record under the scope it was picked in");
});

test("a folder is part of the scope, and so is the user", () => {
  const a = runHook({ search: "?folder=f1", user: "u1" }).ctx._scopeNow();
  const b = runHook({ search: "?folder=f2", user: "u1" }).ctx._scopeNow();
  const c = runHook({ search: "?folder=f1", user: "u2" }).ctx._scopeNow();
  assert.notStrictEqual(a, b);
  assert.notStrictEqual(a, c);
});

test("a picker's stash and events are its own; the browser beside it keeps its scope", async () => {
  const plain = runHook({});
  const pickA = runHook({ browser: "pick-a", picker: true });
  const pickB = runHook({ browser: "pick-b", picker: true });

  assert.ok(!plain.ctx._scopeNow().includes("pick"), "a browser that is not a picker: the scope it always had");
  assert.notStrictEqual(pickA.ctx._scopeNow(), plain.ctx._scopeNow());
  assert.notStrictEqual(pickA.ctx._scopeNow(), pickB.ctx._scopeNow());

  // What the server pushes: a picker names itself, any other browser does not.
  assert.strictEqual(plain.ctx._mine({ keys: ["k"] }), true);
  assert.strictEqual(plain.ctx._mine({ browser: "pick-a", keys: ["k"] }), false);
  assert.strictEqual(pickA.ctx._mine({ browser: "pick-a", keys: ["k"] }), true);
  assert.strictEqual(pickA.ctx._mine({ browser: "pick-b", keys: ["k"] }), false);
  assert.strictEqual(pickA.ctx._mine({ keys: ["k"] }), false);
});

test("Resume in one browser feeds no file to the other, and leftovers go only to their owner", async () => {
  const plain = runHook({});
  const pick = runHook({ browser: "pick-a", picker: true });
  const shared = [];
  const row = (h, k) => ({ id: h.ctx._scopeNow() + "\0" + k, key: k, scope: h.ctx._scopeNow(),
                           name: k, size: 1, blob: {}, tab: "old", touched: 0 });
  shared.push(row(plain, "plain.png"), row(pick, "picked.png"));
  plain.store.rows.push(...shared);
  pick.store.rows.push(...shared);

  plain.ctx._reportLeftovers(false);
  pick.ctx._reportLeftovers(false);
  await settle();

  assert.deepStrictEqual(plain.pushed[0].payload.items.map((i) => i.key), ["plain.png"]);
  assert.deepStrictEqual(pick.pushed[0].payload.items.map((i) => i.key), ["picked.png"]);
});

// ---------------------------------------------------------------------------
// Sending leftovers again without a click: the server names the keys.
// ---------------------------------------------------------------------------

// The pieces of the browser `_resume` touches: a File that remembers what it
// was made from, a DataTransfer, and an Event.
class FakeFile {
  constructor(parts, name, opts) { this.parts = parts; this.name = name; this.type = opts.type; this.lastModified = opts.lastModified; }
}
class FakeTransfer {
  constructor() { this.list = []; this.items = { add: (f) => this.list.push(f) }; }
  get files() { return this.list; }
}

function withBrowser(fn) {
  const saved = { File: globalThis.File, DataTransfer: globalThis.DataTransfer };
  globalThis.File = FakeFile;
  globalThis.DataTransfer = FakeTransfer;
  return Promise.resolve(fn()).finally(() => {
    globalThis.File = saved.File;
    if (saved.DataTransfer === undefined) delete globalThis.DataTransfer; else globalThis.DataTransfer = saved.DataTransfer;
  });
}

function leftover(h, key, extra = {}) {
  const scope = h.ctx._scopeNow();
  const [name] = key.split("|");
  return Object.assign({ id: scope + "\0" + key, key, scope, name, type: "image/png", size: 5, lastModified: 7,
                         blob: { bytes: key }, tab: "old-tab", touched: 0 }, extra);
}

function withInput(h) {
  const input = { events: [], dispatchEvent(ev) { this.events.push(ev); }, files: null };
  h.ctx._root = { querySelector: () => input, addEventListener() {}, removeEventListener() {} };
  return input;
}

test("the server names the keys; the hook feeds those, flagged as a resume, and only those", async () => {
  await withBrowser(async () => {
    const h = runHook({});
    const input = withInput(h);
    h.store.rows.push(leftover(h, "a.png|5|7"), leftover(h, "b.png|5|7"), leftover(h, "c.png|5|7", { blob: null }));

    h.ctx._resume(["a.png|5|7", "c.png|5|7"], true);
    await settle();

    assert.deepStrictEqual(input.files.map((f) => f.name), ["a.png"], "b was not named; c has no bytes to send");
    assert.deepStrictEqual(h.pushed.map((p) => p.payload.items), [[
      { key: "c.png|5|7", name: "c.png", size: 5, blob: false, manual: true }
    ]], "c is there but has no bytes (too large): handed back to be listed, not silently dropped");
    assert.strictEqual(input.files[0].lastModified, 7, "the same key as before");
    assert.strictEqual(input.events.length, 1);
    assert.strictEqual(input.events[0].type, "input");
    assert.strictEqual(input.events[0].__pkUploadResume, true, "the upload manager is told it is a resume");
  });
});

test("the events the server pushes reach _resume with `auto` only when it says so", () => {
  const h = runHook({});
  const handlers = {};
  h.ctx.handleEvent = (name, fn) => { handlers[name] = fn; };
  h.ctx.mounted();
  const calls = [];
  h.ctx._resume = (keys, auto) => calls.push({ keys, auto });

  handlers["phoenix_kit:upload-resume"]({ keys: ["k"], auto: true });
  handlers["phoenix_kit:upload-resume"]({ keys: ["j"] });
  handlers["phoenix_kit:upload-resume"]({ keys: ["x"], auto: true, browser: "some-picker" });
  assert.deepStrictEqual(calls, [{ keys: ["k"], auto: true }, { keys: ["j"], auto: false }]);
});

test("a feed that cannot happen is handed back to the server for the Resume button", async () => {
  await withBrowser(async () => {
    const h = runHook({});
    h.ctx._root = { querySelector: () => null, addEventListener() {}, removeEventListener() {} };
    h.store.rows.push(leftover(h, "a.png|5|7"));

    h.ctx._resume(["a.png|5|7"], true);
    await settle();

    assert.strictEqual(h.pushed.length, 1);
    assert.strictEqual(h.pushed[0].name, "upload_resume_available");
    assert.deepStrictEqual(h.pushed[0].payload.items,
      [{ key: "a.png|5|7", name: "a.png", size: 5, blob: true, manual: true }]);
    assert.ok(!h.ctx._fed["a.png|5|7"], "nothing was fed");
  });
});

test("a click on Resume that cannot feed stays as quiet as it was", async () => {
  await withBrowser(async () => {
    const h = runHook({});
    h.ctx._root = { querySelector: () => null, addEventListener() {}, removeEventListener() {} };
    h.store.rows.push(leftover(h, "a.png|5|7"));
    h.ctx._resume(["a.png|5|7"], false);
    await settle();
    assert.deepStrictEqual(h.pushed, []);
  });
});

test("a file fed back is not offered again by a later look, until it is acknowledged", async () => {
  await withBrowser(async () => {
    const h = runHook({});
    withInput(h);
    h.store.rows.push(leftover(h, "a.png|5|7"));

    h.ctx._resume(["a.png|5|7"], true);
    await settle();
    // The record is still the old page load's (its rewrite has not landed).
    h.ctx._reportLeftovers(false);
    await settle();
    assert.deepStrictEqual(h.pushed, [], "it is on its way");

    h.ctx._forget(["a.png|5|7"]);
    h.store.rows.push(leftover(h, "a.png|5|7"));
    h.ctx._reportLeftovers(false);
    await settle();
    assert.strictEqual(h.pushed.length, 1, "after the acknowledgement it is an ordinary leftover again");
  });
});

test("a reconnect forgets what was fed: the transfer it started died with the socket", async () => {
  const h = runHook({});
  h.ctx._fed["a.png|5|7"] = true;
  h.ctx.reconnected();
  assert.deepStrictEqual(h.ctx._fed, {});
});

test("a pick written while the reconnect looked is looked for once the write is over — and an ordinary pick causes no look", async () => {
  const h = runHook({});
  const looks = [];
  h.ctx._reportLeftovers = (mine) => looks.push(mine);
  const file = (name) => ({ name, size: 5, lastModified: 7, type: "image/png" });

  h.ctx._stash([file("plain.png")]);
  await settle();
  assert.deepStrictEqual(looks, [], "no reconnect, no look: the page is sending it itself");

  h.ctx._stash([file("camera.png")]);
  h.ctx.reconnected();
  assert.deepStrictEqual(looks, [true], "the reconnect's own look");
  await settle();
  assert.deepStrictEqual(looks, [true, true], "and one more, once the write is done");

  h.ctx._stash([file("later.png")]);
  await settle();
  assert.deepStrictEqual(looks, [true, true], "only once");
});

test("a file cancelled in the upload manager is let go of", async () => {
  const h = runHook({});
  const listeners = {};
  h.ctx.handleEvent = () => {};
  h.ctx.el.parentElement = { addEventListener: (n, fn) => { listeners[n] = fn; }, removeEventListener() {} };
  h.ctx.mounted();
  h.ctx._tab = "this-tab";

  h.ctx._live["a.png|5|7"] = true;
  h.ctx._scopes["a.png|5|7"] = h.ctx._scopeNow();
  listeners["pk-upload:cancelled"]({ detail: { keys: ["a.png|5|7"] } });
  await settle();

  assert.deepStrictEqual(h.store.deleted, [h.ctx._scopeNow() + "\0a.png|5|7"]);
  assert.ok(!h.ctx._live["a.png|5|7"]);
});

// ---------------------------------------------------------------------------
// Whose records are abandoned: Web Locks where the browser has them.
// ---------------------------------------------------------------------------

const LOCK = "phoenix_kit_upload_stash:";

// navigator.locks as far as the hook uses it: `held` names the tabs whose lock
// some page holds; an `ifAvailable` request says so with a null lock.
function fakeLocks(held = {}, { defer = false } = {}) {
  return {
    held,
    requests: [],
    pending: [],
    // With `defer`, a lock to hold is granted only when the test says so.
    grant() { return this.pending.splice(0).map((fn) => fn()); },
    request(name, opts, fn) {
      if (typeof opts === "function") { fn = opts; opts = {}; }
      this.requests.push({ name, opts });
      const tab = name.slice(LOCK.length);
      if (defer && !opts.ifAvailable) { this.pending.push(() => fn({ name })); return Promise.resolve(); }
      if (opts.ifAvailable) return Promise.resolve(held[tab] ? fn(null) : fn({ name }));
      held[tab] = true;
      return Promise.resolve(fn({ name }));
    }
  };
}

test("a record whose tab holds no lock is a leftover at once, however fresh it is", async () => {
  const h = runHook({ locks: fakeLocks() });
  h.store.rows.push(leftover(h, "a.png|5|7", { touched: h.now() - 200 }));

  h.ctx._reportLeftovers(false);
  await settle();

  assert.deepStrictEqual(h.pushed[0].payload.items.map((i) => i.key), ["a.png|5|7"],
    "no waiting for the 15 s stale rule: its page is gone");
  assert.deepStrictEqual(h.timers.filter((t) => !t.cleared && t.ms >= 1000), []);
});

test("a record whose tab holds its lock is not abandoned, however long it has been quiet", async () => {
  const locks = fakeLocks({ "old-tab": true });
  const h = runHook({ locks });
  h.store.rows.push(leftover(h, "a.png|5|7", { touched: 0 }));

  h.ctx._reportLeftovers(false);
  await settle();
  assert.deepStrictEqual(h.pushed, [], "a throttled background tab is still uploading it");
  const look = h.timers.find((t) => !t.cleared && t.ms === 5000);
  assert.ok(look, "it is looked at again");

  delete locks.held["old-tab"]; // the tab closes
  look.fn();
  await settle();
  assert.deepStrictEqual(h.pushed[0].payload.items.map((i) => i.key), ["a.png|5|7"]);
});

test("a look still running when the hook is destroyed reports nothing and schedules nothing", async () => {
  const h = runHook({ locks: fakeLocks({ "old-tab": true }) });
  h.store.rows.push(leftover(h, "a.png|5|7", { touched: 0 }));
  h.store.rows.push(leftover(h, "b.png|5|7", { tab: "gone-tab" }));

  h.ctx._reportLeftovers(false);
  h.ctx.destroyed();
  await settle();

  assert.deepStrictEqual(h.pushed, [], "a held lock and a free one, and nobody left to tell");
  assert.deepStrictEqual(h.timers.filter((t) => !t.cleared && t.ms >= 1000), [],
    "`destroyed` has cleared the timers already: a new one would run for good");
});

test("one lock check per tab, however many records it left", async () => {
  const locks = fakeLocks();
  const h = runHook({ locks });
  h.store.rows.push(leftover(h, "a.png|5|7"), leftover(h, "b.png|5|7"), leftover(h, "c.png|5|7", { tab: "other" }));

  h.ctx._reportLeftovers(false);
  await settle();
  assert.deepStrictEqual(locks.requests.map((r) => r.name).sort(), [LOCK + "old-tab", LOCK + "other"]);
  assert.strictEqual(h.pushed[0].payload.items.length, 3);
});

test("this tab's own records are never checked against locks", async () => {
  const locks = fakeLocks();
  const h = runHook({ locks });
  h.store.rows.push(leftover(h, "a.png|5|7", { tab: "this-tab" }));
  h.ctx._reportLeftovers(false);
  await settle();
  assert.deepStrictEqual(h.pushed, []);
  assert.deepStrictEqual(locks.requests, []);
});

test("the hook holds a lock named after its tab until it is destroyed", () => {
  const locks = fakeLocks();
  const h = runHook({ locks });
  h.ctx.handleEvent = () => {};
  h.ctx.mounted();

  assert.strictEqual(locks.requests[0].name, LOCK + h.ctx._tab);
  assert.strictEqual(typeof h.ctx._release, "function", "the lock is kept, not given back");
  let released = false;
  const release = h.ctx._release;
  h.ctx._release = () => { released = true; release(); };
  h.ctx.destroyed();
  assert.ok(released);
});

// ---------------------------------------------------------------------------
// How long ago a copy was picked: the server's guard against an old marker.
// ---------------------------------------------------------------------------

test("a record remembers when it was picked, and the report says how long ago", async () => {
  const h = runHook({});
  const file = { name: "a.png", size: 5, lastModified: 7, type: "image/png" };
  h.ctx._stash([file]);
  const picked = h.store.put[0].picked;
  assert.strictEqual(picked, h.now());

  h.tick(4000);
  h.store.rows.length = 0;
  h.store.rows.push(Object.assign({}, h.store.put[0], { tab: "old-tab", touched: 0 }));
  h.ctx._reportLeftovers(false);
  await settle();
  assert.strictEqual(h.pushed[0].payload.items[0].age_ms, 4000);
});

test("a record from before `picked` existed is reported without an age", async () => {
  const h = runHook({});
  h.store.rows.push(leftover(h, "a.png|5|7", { touched: 0 }));
  h.ctx._reportLeftovers(false);
  await settle();
  assert.ok(!("age_ms" in h.pushed[0].payload.items[0]));
});

// ---------------------------------------------------------------------------
// Keys the server asked for that are no longer here.
// ---------------------------------------------------------------------------

test("a re-send asked for whose record is gone is handed back as a row to add again", async () => {
  await withBrowser(async () => {
    const h = runHook({});
    withInput(h);
    h.ctx._resume(["my|photo.png|5|7"], true);
    await settle();
    assert.deepStrictEqual(h.pushed.map((p) => p.payload.items), [[
      { key: "my|photo.png|5|7", name: "my|photo.png", size: 5, blob: false, manual: true, gone: true }
    ]]);
  });
});

test("…unless the file was let go of on purpose: the request only crossed the acknowledgement", async () => {
  await withBrowser(async () => {
    const h = runHook({});
    withInput(h);
    h.ctx._forget(["a.png|5|7"]);
    h.ctx._resume(["a.png|5|7"], true);
    await settle();
    assert.deepStrictEqual(h.pushed, []);

    // Picked again later, it is a file like any other.
    h.ctx._stash([{ name: "a.png", size: 5, lastModified: 7, type: "image/png" }]);
    h.store.rows.length = 0;
    h.ctx._resume(["a.png|5|7"], true);
    await settle();
    assert.strictEqual(h.pushed.length, 1);
  });
});

test("a feed and a hand-back can happen together: one report for what could not be sent", async () => {
  await withBrowser(async () => {
    const h = runHook({});
    const input = withInput(h);
    h.store.rows.push(leftover(h, "a.png|5|7"));
    h.ctx._resume(["a.png|5|7", "gone.png|5|7"], true);
    await settle();
    assert.deepStrictEqual(input.files.map((f) => f.name), ["a.png"]);
    assert.deepStrictEqual(h.pushed.map((p) => p.payload.items.map((i) => i.key)), [["gone.png|5|7"]]);
  });
});

// ---------------------------------------------------------------------------
// Leftovers the server held back: asked about again when a batch ends.
// ---------------------------------------------------------------------------

test("a batch ending in the upload manager makes the hook report leftovers again", () => {
  const h = runHook({});
  const listeners = {};
  h.ctx.handleEvent = () => {};
  h.ctx.el.parentElement = { addEventListener: (n, fn) => { listeners[n] = fn; }, removeEventListener() {} };
  h.ctx.mounted();
  const looks = [];
  h.ctx._reportLeftovers = (mine, held) => looks.push([mine, held]);

  listeners["pk-upload:batch-complete"]({ detail: {} });
  assert.deepStrictEqual(looks, [[false, undefined], [true, true]],
    "other page loads' records, and this tab's own that the server has not asked for yet");
});

test("a lock still being asked for when the hook is destroyed is let go of the moment it is granted", () => {
  const locks = fakeLocks({}, { defer: true });
  const h = runHook({ locks });
  h.ctx.handleEvent = () => {};
  h.ctx.mounted();
  assert.strictEqual(locks.pending.length, 1, "asked for, not granted yet");

  h.ctx.destroyed();
  const [held] = locks.grant();

  assert.strictEqual(held, undefined, "the callback returns at once, which releases the lock");
  assert.strictEqual(h.ctx._release, undefined);
});

test("a lock granted before the hook is destroyed is kept until then", () => {
  const locks = fakeLocks({}, { defer: true });
  const h = runHook({ locks });
  h.ctx.handleEvent = () => {};
  h.ctx.mounted();
  const [held] = locks.grant();
  assert.ok(held instanceof Promise, "held for as long as the promise is pending");
  assert.strictEqual(typeof h.ctx._release, "function");
});

test("a tab another page keeps holding is looked at less and less often", async () => {
  const locks = fakeLocks({ "old-tab": true });
  const h = runHook({ locks });
  h.store.rows.push(leftover(h, "a.png|5|7", { touched: 0 }));

  const waits = [];
  for (let i = 0; i < 5; i++) {
    h.ctx._reportLeftovers(false);
    await settle();
    waits.push(h.timers.filter((t) => !t.cleared).pop().ms);
  }
  assert.deepStrictEqual(waits, [5000, 15000, 60000, 60000, 60000]);

  // Its page goes: reported, and the next one that holds a lock starts again.
  delete locks.held["old-tab"];
  h.ctx._reportLeftovers(false);
  await settle();
  assert.strictEqual(h.pushed.length, 1);
  assert.strictEqual(h.ctx._lockLooks, 0);
});

// ---------------------------------------------------------------------------
// Leftovers reported after a reconnect but not asked for yet (no room).
// ---------------------------------------------------------------------------

test("what the server did not ask for after a reconnect is asked about again, once, until it is sent", async () => {
  await withBrowser(async () => {
    const h = runHook({});
    const input = withInput(h);
    for (const key of ["a.png|5|7", "b.png|5|7", "c.png|5|7"]) {
      h.store.rows.push(leftover(h, key, { tab: "this-tab" }));
      h.ctx._live[key] = true;
    }

    h.ctx._reportLeftovers(true);
    await settle();
    assert.deepStrictEqual(h.pushed[0].payload.items.map((i) => i.key), ["a.png|5|7", "b.png|5|7", "c.png|5|7"]);
    assert.deepStrictEqual(h.ctx._live, {}, "reported: no longer just live");

    // The server has room for one.
    h.ctx._resume(["a.png|5|7"], true);
    await settle();
    assert.deepStrictEqual(input.files.map((f) => f.name), ["a.png"]);
    h.pushed.length = 0;

    // A batch ends: the other two are asked about again; a is on its way.
    h.ctx._reportLeftovers(true, true);
    await settle();
    assert.deepStrictEqual(h.pushed[0].payload.items.map((i) => i.key), ["b.png|5|7", "c.png|5|7"]);

    // Cancelled in the manager, c is let go of and is not asked about again.
    h.ctx._forget(["c.png|5|7"]);
    h.pushed.length = 0;
    h.ctx._reportLeftovers(true, true);
    await settle();
    assert.deepStrictEqual(h.pushed[0].payload.items.map((i) => i.key), ["b.png|5|7"]);
  });
});

test("a batch ending asks only about what was reported before, not about files still being sent", async () => {
  const h = runHook({});
  h.store.rows.push(leftover(h, "queued.png|5|7", { tab: "this-tab" }));
  h.ctx._live["queued.png|5|7"] = true; // picked and waiting in the manager's queue

  h.ctx._reportLeftovers(true, true);
  await settle();
  assert.deepStrictEqual(h.pushed, []);
});

test("a second reconnect reports what is still held back, with what is live", async () => {
  const h = runHook({});
  h.store.rows.push(leftover(h, "held.png|5|7", { tab: "this-tab" }), leftover(h, "live.png|5|7", { tab: "this-tab" }));
  h.ctx._held["held.png|5|7"] = true;
  h.ctx._live["live.png|5|7"] = true;

  h.ctx._reportLeftovers(true);
  await settle();
  assert.deepStrictEqual(h.pushed[0].payload.items.map((i) => i.key).sort(), ["held.png|5|7", "live.png|5|7"]);
});

// ---------------------------------------------------------------------------
// Another upload inside the browser's root (the cover-image picker, a
// MediaSelectorModal with an upload of its own) is not this browser's.
// ---------------------------------------------------------------------------

// The hook mounted with its upload's ref, on a root that records listeners.
function mountedWithRef(ref) {
  const h = runHook({});
  const listeners = {};
  h.ctx.el.dataset.uploadRef = ref;
  h.ctx.el.parentElement = {
    addEventListener: (type, fn) => { listeners[type] = fn; },
    removeEventListener() {},
  };
  h.ctx.mounted();
  const stashed = [];
  h.ctx._stash = (files) => stashed.push(files.map((f) => f.name));
  return { h, listeners, stashed };
}

function fileInput(ref, names) {
  return {
    tagName: "INPUT", type: "file",
    hasAttribute: (a) => a === "data-phx-upload-ref",
    getAttribute: (a) => (a === "data-phx-upload-ref" ? ref : null),
    files: names.map((name) => ({ name, size: 1, lastModified: 1 })),
  };
}

test("only files picked into the browser's own upload are stashed", () => {
  const { listeners, stashed } = mountedWithRef("phx-own");
  listeners.input({ target: fileInput("phx-cover", ["cover.png"]) });
  listeners.change({ target: fileInput("phx-cover", ["cover.png"]) });
  assert.deepStrictEqual(stashed, [], "the cover picker's pick is not this browser's leftover");
  listeners.input({ target: fileInput("phx-own", ["mine.png"]) });
  assert.deepStrictEqual(stashed, [["mine.png"]]);

  // A hook rendered without a ref (an older template) keeps taking any upload.
  const old = mountedWithRef("");
  old.listeners.input({ target: fileInput("phx-cover", ["cover.png"]) });
  assert.deepStrictEqual(old.stashed, [["cover.png"]]);
});

test("another upload manager's batch and cancel events are not this stash's", () => {
  const { h, listeners } = mountedWithRef("phx-own");
  const forgot = [];
  const looked = [];
  h.ctx._forget = (keys) => forgot.push(keys);
  h.ctx._reportLeftovers = (mine) => looked.push(mine);
  const from = (ref) => ({ dataset: { uploadRef: ref } });

  listeners["pk-upload:cancelled"]({ target: from("phx-cover"), detail: { keys: ["k"] } });
  listeners["pk-upload:batch-complete"]({ target: from("phx-cover") });
  assert.deepStrictEqual(forgot, []);
  assert.deepStrictEqual(looked, []);

  listeners["pk-upload:cancelled"]({ target: from("phx-own"), detail: { keys: ["k"] } });
  listeners["pk-upload:batch-complete"]({ target: from("phx-own") });
  assert.deepStrictEqual(forgot, [["k"]]);
  assert.deepStrictEqual(looked, [false, true]);
});

test("a resume feeds the browser's own upload input, never another one in the root", async () => {
  await withBrowser(async () => {
    const h = runHook({});
    h.ctx.el.dataset.uploadRef = "phx-own";
    const own = { events: [], dispatchEvent(ev) { this.events.push(ev); }, files: null };
    const cover = { events: [], dispatchEvent(ev) { this.events.push(ev); }, files: null };
    const asked = [];
    h.ctx._root = {
      // The cover picker's input comes first for any selector but the ref's.
      querySelector: (sel) => { asked.push(sel); return sel.includes('"phx-own"') ? own : cover; },
      addEventListener() {}, removeEventListener() {},
    };
    h.store.rows.push(leftover(h, "a.png|5|7"));

    h.ctx._resume(["a.png|5|7"], true);
    await settle();

    assert.deepStrictEqual(asked, ['input[type=file][data-phx-upload-ref="phx-own"]']);
    assert.deepStrictEqual(own.files.map((f) => f.name), ["a.png"]);
    assert.deepStrictEqual(cover.events, []);
  });
});

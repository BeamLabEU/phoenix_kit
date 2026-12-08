"use strict";

// WebKit on iOS and iPadOS draws a PDF in an <iframe> as a picture of its first
// page. There, and only there, the `PdfPages` hook draws the pages with PDF.js.
// These tests run both shipped bundles and mount the hook with a stand-in for
// the library; what a real iPad draws stays a check on the device.
//
//   node --test test/js/pdf_pages.test.cjs

const test = require("node:test");
const assert = require("node:assert/strict");
const { createEnv, makeHook } = require("./support/pk_env.cjs");

const tick = () => new Promise((r) => setTimeout(r, 0));
const settle = async () => { for (let i = 0; i < 8; i++) await tick(); };

const WORKER = "https://app.test/assets/vendor/lib/pdfjs_worker-6.5.438-cafebabe.js?vsn=d";

// A PDF.js stand-in: `pages` pages of 600×800, each render recorded.
function fakePdfJs({ pages = 3, failOpen = false } = {}) {
  const lib = {
    GlobalWorkerOptions: { workerSrc: "" },
    opened: [],
    rendered: [],
    cancelled: [],
    destroyed: 0,
    getDocument(source) {
      lib.opened.push(source);
      const doc = {
        numPages: pages,
        getPage: (n) =>
          Promise.resolve({
            getViewport: ({ scale }) => ({ width: 600 * scale, height: 800 * scale }),
            render: ({ canvas, viewport }) => {
              lib.rendered.push({ n, canvas, viewport });
              return { promise: Promise.resolve(), cancel: () => lib.cancelled.push(n) };
            },
          }),
      };
      return {
        promise: failOpen ? Promise.reject(new Error("no such file")) : Promise.resolve(doc),
        destroy: () => { lib.destroyed += 1; },
      };
    },
  };
  return lib;
}

// Mounts the hook on a pane 400px wide. `ios` is what `-webkit-touch-callout`
// answers; `load` is what the loader resolves to (or rejects with).
function mount({ ios = true, lib = fakePdfJs(), loadFails = false } = {}) {
  const env = createEnv();
  env.load("phoenix_kit.js");

  const loads = [];
  // The admin file captures the loader as it evaluates, so the stand-in goes in
  // before it. The real one uses import(), which a vm context cannot run.
  env.window.PhoenixKitInternals.loadVendored = (name, key, opts) => {
    loads.push({ name, key, opts });
    return loadFails ? Promise.reject(new Error("blocked")) : Promise.resolve(lib);
  };
  env.window.PhoenixKitLibraries.urls = (key) => (key === "pdfjs_worker" ? { local: WORKER } : null);
  env.window.CSS = { supports: (prop, value) => ios && prop === "-webkit-touch-callout" && value === "none" };

  const observers = [];
  env.window.IntersectionObserver = function (callback, options) {
    this.callback = callback;
    this.options = options;
    this.observed = [];
    this.observe = (target) => this.observed.push(target);
    this.disconnect = () => { this.disconnected = true; };
    observers.push(this);
  };
  env.load("phoenix_kit_admin.js");

  const part = () => {
    const el = env.makeEl("div");
    el.classes = new Set(["hidden"]);
    el.classList = {
      add: (c) => el.classes.add(c),
      remove: (c) => el.classes.delete(c),
      contains: (c) => el.classes.has(c),
    };
    return el;
  };
  const parts = {
    "[data-pdf-scroll]": Object.assign(part(), { clientWidth: 400, clientHeight: 600, scrollTop: 0 }),
    "[data-pdf-list]": part(),
    "[data-pdf-loading]": part(),
    "[data-pdf-counter]": part(),
    "[data-pdf-fallback]": part(),
  };
  for (const name of ["[data-pdf-scroll]", "[data-pdf-list]", "[data-pdf-loading]"]) parts[name].classes.clear();

  // Boxes the hook makes are as wide as the pane and stacked 541px apart.
  const createElement = env.document.createElement;
  let made = 0;
  env.document.createElement = (tag) => {
    const el = createElement(tag);
    el.clientWidth = 400;
    if (tag === "div") el.offsetTop = 8 + 541 * made++;
    return el;
  };

  const el = env.makeEl("div");
  el.setAttribute("data-pdf-url", "/file/x/original/y");
  el.querySelector = (selector) => parts[selector] || null;

  const hook = makeHook(env.window.PhoenixKitAdminHooks.PdfPages, el);
  hook.mounted();

  // What the browser would tell the hook about a page coming near or leaving.
  const see = (n, isIntersecting) => {
    const box = parts["[data-pdf-list]"].children[n - 1];
    observers[0].callback([{ target: box, isIntersecting }]);
  };

  return { env, hook, lib, loads, parts, observers, see };
}

test("a browser whose frame shows the whole PDF never asks for PDF.js", async () => {
  const { loads, parts } = mount({ ios: false });
  await settle();

  assert.equal(loads.length, 0);
  assert.equal(parts["[data-pdf-list]"].children.length, 0);
});

test("on iOS WebKit the library is loaded as a module and given its worker's URL", async () => {
  const { loads, lib } = mount();
  await settle();

  assert.equal(loads.length, 1);
  assert.equal(loads[0].key, "pdfjs");
  assert.equal(loads[0].opts.module, true);
  assert.equal(lib.GlobalWorkerOptions.workerSrc, WORKER);
  assert.equal(lib.opened.length, 1);
  assert.equal(lib.opened[0].url, "/file/x/original/y");
});

test("every page gets a box of its shape, and nothing is drawn until one is near", async () => {
  const { lib, parts, observers } = mount({ lib: fakePdfJs({ pages: 340 }) });
  await settle();

  const boxes = parts["[data-pdf-list]"].children;
  assert.equal(boxes.length, 340);
  assert.equal(boxes[0].style.aspectRatio, "600 / 800");
  assert.equal(boxes[339].getAttribute("data-pdf-page"), "340");
  assert.equal(observers[0].observed.length, 340);
  assert.equal(observers[0].options.root, parts["[data-pdf-scroll]"]);
  assert.equal(lib.rendered.length, 0, "340 canvases would not fit in an iPad's tab");

  assert.ok(parts["[data-pdf-loading]"].classes.has("hidden"));
  assert.ok(!parts["[data-pdf-counter]"].classes.has("hidden"));
  assert.equal(parts["[data-pdf-counter]"].textContent, "1 / 340");
});

test("the counter names the page in the middle of the pane", async () => {
  const { hook, parts } = mount({ lib: fakePdfJs({ pages: 340 }) });
  await settle();

  // 600px of pane over boxes 541px apart: the middle of the pane, scrolled to
  // the top of page 100, is still on page 100.
  parts["[data-pdf-scroll]"].scrollTop = 8 + 541 * 99;
  hook._onScroll();
  await settle();

  assert.equal(parts["[data-pdf-counter]"].textContent, "100 / 340");
});

test("a page that comes near is drawn at the pane's width, and emptied when it leaves", async () => {
  const { env, lib, parts, see } = mount();
  env.window.devicePixelRatio = 2;
  await settle();

  see(2, true);
  await settle();

  assert.equal(lib.rendered.length, 1);
  const { n, canvas, viewport } = lib.rendered[0];
  assert.equal(n, 2);
  // 400 CSS px at 2× over a 600pt page.
  assert.equal(canvas.width, 800);
  assert.equal(Math.round(viewport.width), 800);
  const box = parts["[data-pdf-list]"].children[1];
  assert.deepEqual(box.children, [canvas]);

  see(2, false);
  assert.equal(canvas.width, 0, "a dropped canvas still counts against the tab until it is collected");
  assert.equal(canvas.removed, true);

  // Near again: drawn again.
  see(2, true);
  await settle();
  assert.equal(lib.rendered.length, 2);
});

test("a page is drawn once however often it is reported near", async () => {
  const { lib, see } = mount();
  await settle();

  see(1, true);
  see(1, true);
  await settle();
  see(1, true);
  await settle();

  assert.equal(lib.rendered.length, 1);
});

test("a canvas is never larger than iOS allows", async () => {
  const { env, lib, see } = mount();
  env.window.devicePixelRatio = 2;
  env.document.createElement = ((make) => (tag) => Object.assign(make(tag), { clientWidth: 3000 }))(env.makeEl);
  await settle();

  see(1, true);
  await settle();

  const { canvas } = lib.rendered[0];
  assert.ok(canvas.width * canvas.height <= 5000000, `${canvas.width}×${canvas.height}`);
  assert.ok(canvas.width > 1000);
});

for (const [why, opts] of [
  ["the library cannot be loaded", { loadFails: true }],
  ["the file cannot be opened", { lib: fakePdfJs({ failOpen: true }) }],
]) {
  test(`when ${why}, the link that opens the file takes over`, async () => {
    const { parts } = mount(opts);
    await settle();

    const fallback = parts["[data-pdf-fallback]"];
    assert.ok(!fallback.classes.has("hidden"));
    assert.ok(fallback.classes.has("flex"));
    assert.ok(parts["[data-pdf-scroll]"].classes.has("hidden"));
    assert.ok(parts["[data-pdf-loading]"].classes.has("hidden"));
  });
}

test("closing the viewer frees the canvases and the document", async () => {
  const { hook, lib, observers, see } = mount();
  await settle();
  see(1, true);
  await settle();
  const { canvas } = lib.rendered[0];

  hook.destroyed();

  assert.equal(canvas.width, 0);
  assert.equal(observers[0].disconnected, true);
  assert.equal(lib.destroyed, 1);
});

test("a viewer closed while the library loads draws nothing", async () => {
  const { hook, lib, parts } = mount();
  hook.destroyed();
  await settle();

  assert.equal(lib.opened.length, 0);
  assert.equal(parts["[data-pdf-list]"].children.length, 0);
});

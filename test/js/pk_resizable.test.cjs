// Pins PkResizable, the hook of `<.resizable_modal>`'s box.
//
// The dialog centres its box, so a drag moves both opposite edges: the size
// changes by twice the pointer's travel. What is kept in localStorage is the
// size the person saw, not what the pointer did; a press that barely moves is
// a click; below 640px there is nothing to resize.
//
// The hook is lifted out of the public bundle and run against a stand-in DOM
// (the way viewer_pane_fit.test.cjs does it for the viewer).
//
//   node --test test/js/pk_resizable.test.cjs

const fs = require("fs");
const path = require("path");
const assert = require("node:assert");
const { test } = require("node:test");

const SOURCE = path.join(__dirname, "..", "..", "priv", "static", "assets", "phoenix_kit.js");
const src = fs.readFileSync(SOURCE, "utf8");

function liftHook() {
  // The size helper the hook shares with the instant stand-in sits above it.
  const start = src.indexOf("  var PK_RESIZABLE = {");
  assert.notStrictEqual(start, -1, "could not find the PkResizable size helper");
  const hookStart = src.indexOf("  window.PhoenixKitHooks.PkResizable = {");
  assert.notStrictEqual(hookStart, -1, "could not find the PkResizable hook");
  const end = src.indexOf("\n  };", hookStart) + "\n  };".length;
  return new Function(
    "window", "document", "setTimeout", "clearTimeout", "CustomEvent",
    "window.PhoenixKitHooks = {};" + src.slice(start, end) +
      "; return { hook: window.PhoenixKitHooks.PkResizable, sizing: PK_RESIZABLE };"
  );
}

// A box of 600x400 (what the server rendered) with grips; `opts.stored` is
// what localStorage holds for its key, `opts.width` the window's width.
function page(opts) {
  const o = Object.assign({ width: 1280, height: 800, stored: null, attrs: {}, boxW: 600, boxH: 400 }, opts || {});
  const store = {};
  if (o.stored !== null) store["pk:resizable:compose"] = typeof o.stored === "string" ? o.stored : JSON.stringify(o.stored);
  if (o.storedPortrait) store["pk:resizable:compose:portrait"] = JSON.stringify(o.storedPortrait);
  const p = { store, writes: [], captured: [], released: [], listeners: {}, winListeners: {} };
  // What the hook announces to whatever lives inside the box, with the width
  // it had at that moment; and the timers it sets.
  p.events = [];
  p.timers = [];
  p.cleared = [];
  p.priorities = {};
  p.winCapture = {};

  const attrs = Object.assign({ "data-size-key": "compose", "data-min-width": "320", "data-min-height": "240" }, o.attrs);
  const props = {};
  const style = {
    setProperty: (k, v, priority) => { props[k] = v; p.priorities[k] = priority || ""; },
    removeProperty: (k) => { delete props[k]; delete p.priorities[k]; },
  };
  const grips = {};
  const el = {
    style,
    dataset: {},
    getAttribute: (n) => (n in attrs ? attrs[n] : null),
    contains: (n) => n === el || Object.values(grips).includes(n),
    // A tall box is as high as its inline height says, but never less than
    // `opts.contentMin` (the stylesheet's min-height); `p.gone`, out of the page.
    getBoundingClientRect: () => ({
      width: p.boxW,
      height: p.gone ? 0 : el.dataset.pkResized === "tall"
        ? Math.max(o.contentMin || 0, parseFloat(props.height))
        : p.boxH,
    }),
    addEventListener: (t, fn) => (p.listeners[t] = fn),
    dispatchEvent: (e) => p.events.push([e.type, props.width]),
    // The picture pane as it is on screen, squeezed by a set height. The hook
    // has no business reading it: a minimum taken from it only ever grew.
    querySelector: () => (o.contentMin ? { offsetHeight: el.getBoundingClientRect().height - 160 } : null),
  };
  p.boxW = o.boxW;
  p.boxH = o.boxH;
  for (const dir of ["n", "s", "e", "w", "ne", "nw", "se", "sw"]) {
    grips[dir] = {
      getAttribute: () => dir,
      closest: (sel) => (sel === '[phx-hook="PkResizable"]' ? el : null),
      setPointerCapture: (id) => p.captured.push(id),
      releasePointerCapture: (id) => p.released.push(id),
    };
  }
  const rootStyle = { userSelect: "" };
  const window = {
    innerWidth: o.width,
    innerHeight: o.height,
    localStorage: {
      getItem: (k) => (k in store ? store[k] : null),
      setItem: (k, v) => { store[k] = v; p.writes.push(v); },
      removeItem: (k) => { delete store[k]; p.writes.push(null); },
    },
    matchMedia: (query) => {
      const rem = /^\(min-width: ([\d.]+)rem\)$/.exec(query);
      assert.ok(rem, "unexpected media query " + query);
      return { matches: window.innerWidth >= Number(rem[1]) * (o.rootFont || 16) };
    },
    addEventListener: (t, fn, capture) => { (capture ? p.winCapture : p.winListeners)[t] = fn; },
    removeEventListener: (t, fn, capture) => { delete (capture ? p.winCapture : p.winListeners)[t]; },
    // How far down the window the box hangs.
    getComputedStyle: () => ({ marginTop: (o.marginTop || 0) + "px" }),
  };
  p.window = window;
  p.el = el;
  p.props = props;
  p.root = rootStyle;
  const lifted = liftHook()(
    window,
    { documentElement: { style: rootStyle } },
    (fn) => p.timers.push(fn),
    (id) => p.cleared.push(id),
    function CustomEvent(type) { this.type = type; }
  );
  p.hook = lifted.hook;
  p.sizing = lifted.sizing;
  p.grips = grips;
  p.mount = () => {
    const cx = Object.create(p.hook);
    cx.el = el;
    p.hook.mounted.call(cx);
    p.cx = cx;
    return cx;
  };
  const target = (dir) => ({ closest: () => grips[dir] });
  p.down = (dir, x, y, extra) => p.listeners.pointerdown(Object.assign({ target: target(dir), button: 0, clientX: x, clientY: y, pointerId: 1, preventDefault() {} }, extra));
  p.move = (x, y, extra) => p.listeners.pointermove(Object.assign({ clientX: x, clientY: y, pointerId: 1, buttons: 1 }, extra));
  p.up = () => p.listeners.pointerup({ pointerId: 1 });
  p.dbl = (dir) => p.listeners.dblclick({ target: target(dir) });
  p.drag = (dir, from, to) => { p.down(dir, from[0], from[1]); p.move(to[0], to[1]); p.up(); };
  p.kept = (suffix) => {
    const raw = p.store["pk:resizable:compose" + (suffix || "")];
    return raw ? JSON.parse(raw) : null;
  };
  p.turn = (width, height) => {
    p.window.innerWidth = width;
    p.window.innerHeight = height;
    p.winListeners.resize();
  };
  return p;
}

test("a drag changes the size by twice the pointer's travel: both opposite edges move", () => {
  const p = page();
  p.mount();
  p.drag("e", [900, 300], [950, 300]);
  assert.strictEqual(p.props.width, "700px"); // 600 + 2 * 50
  assert.strictEqual(p.props["max-width"], "none");
  assert.strictEqual(p.props.height, undefined, "an east drag leaves the height alone");
});

test("each edge and corner moves its own axes in the right direction", () => {
  const cases = [
    ["w", [100, 0], [80, 0], 640, undefined],  // the west edge going out widens
    ["s", [0, 600], [0, 630], undefined, 460],
    ["n", [0, 100], [0, 70], undefined, 460],  // the north edge going up makes it taller
    ["se", [900, 600], [910, 620], 620, 440],
    ["nw", [100, 100], [90, 80], 620, 440],
  ];
  for (const [dir, a, b, w, h] of cases) {
    const p = page();
    p.mount();
    p.drag(dir, a, b);
    assert.strictEqual(p.props.width, w === undefined ? undefined : w + "px", dir + " width");
    assert.strictEqual(p.props.height, h === undefined ? undefined : h + "px", dir + " height");
  }
});

test("never smaller than the minimum, never larger than the viewport less the margin", () => {
  const small = page();
  small.mount();
  small.drag("e", [900, 300], [100, 300]);
  assert.strictEqual(small.props.width, "320px");

  const big = page({ width: 1280 });
  big.mount();
  big.drag("e", [900, 300], [1270, 300]);
  assert.strictEqual(big.props.width, "1248px"); // 1280 - 2 * 16

  const tall = page({ height: 800 });
  tall.mount();
  tall.drag("s", [0, 400], [0, 790]);
  assert.strictEqual(tall.props.height, "768px");
});

test("keeps in localStorage the size that was shown, not what the pointer did", () => {
  const small = page();
  small.mount();
  small.drag("e", [900, 300], [100, 300]); // the pointer says -> 600 - 1600 < 0
  assert.deepStrictEqual(small.kept(), { w: 320 });

  const big = page();
  big.mount();
  big.drag("e", [900, 300], [1270, 300]); // the pointer says 1340
  assert.deepStrictEqual(big.kept(), { w: 1248 });
});

test("reads a kept size when it is put on the page, and applies it clamped to this window", () => {
  const p = page({ stored: { w: 800, h: 500 } });
  p.mount();
  assert.strictEqual(p.props.width, "800px");
  assert.strictEqual(p.props.height, "500px");
  assert.strictEqual(p.props["max-height"], "none");
  assert.strictEqual(p.el.dataset.pkResized, "true");

  const narrow = page({ stored: { w: 1200 }, width: 900 });
  narrow.mount();
  assert.strictEqual(narrow.props.width, "868px", "a smaller window shrinks the box");
  assert.deepStrictEqual(narrow.kept(), { w: 1200 }, "…without forgetting the kept size");
});

test("a kept size that is not a size is ignored", () => {
  for (const stored of ["{not json", "null", "5", "{}", JSON.stringify({ w: 0 }), JSON.stringify({ w: "wide" }), JSON.stringify({ w: "800", h: "500" })]) {
    const p = page({ stored });
    p.mount();
    assert.deepStrictEqual(p.props, {}, String(stored));
    assert.strictEqual(p.el.dataset.pkResized, undefined, String(stored));
  }
});

test("a double click on a grip forgets the size and gives the box back to the server", () => {
  const p = page({ stored: { w: 800, h: 500 } });
  p.mount();
  p.dbl("e");
  assert.strictEqual(p.kept(), null);
  assert.deepStrictEqual(p.props, {}, "the hook's inline size is gone");
  assert.strictEqual(p.el.dataset.pkResized, undefined);
});

test("a press that barely moves is a click: nothing is fixed, nothing is kept", () => {
  const p = page();
  p.mount();
  p.drag("e", [900, 300], [902, 301]);
  assert.deepStrictEqual(p.props, {});
  assert.strictEqual(p.kept(), null);
  assert.strictEqual(p.root.userSelect, "", "text selection is back");
  assert.deepStrictEqual(p.writes, []);

  // Past the threshold the size follows the whole travel, not what is left of it.
  p.down("e", 900, 300);
  p.move(903, 300);
  assert.deepStrictEqual(p.props, {});
  p.move(910, 300);
  assert.strictEqual(p.props.width, "620px");
  p.up();
});

test("moving along a single edge leaves its responsive size alone", () => {
  for (const [dir, end] of [["e", [901, 320]], ["s", [920, 301]]]) {
    const p = page();
    p.mount();
    p.drag(dir, [900, 300], end);
    assert.deepStrictEqual(p.props, {});
    assert.deepStrictEqual(p.writes, []);
    assert.deepStrictEqual(p.events, []);
  }
});

test("the page's text selection is off during a drag and back after it", () => {
  const p = page();
  p.mount();
  p.down("e", 900, 300);
  assert.strictEqual(p.root.userSelect, "none");
  assert.deepStrictEqual(p.captured, [1]);
  p.move(950, 300);
  p.up();
  assert.strictEqual(p.root.userSelect, "");
  assert.deepStrictEqual(p.released, [1]);
});

test("a drag that loses pointer capture ends there and keeps what is on screen", () => {
  const p = page();
  p.mount();
  p.down("e", 900, 300);
  p.move(950, 300);
  p.listeners.lostpointercapture({ pointerId: 1 });
  assert.strictEqual(p.root.userSelect, "");
  assert.deepStrictEqual(p.kept(), { w: 700 });
  p.move(1000, 300); // a later move is nobody's drag
  assert.strictEqual(p.props.width, "700px");
});

test("a move with no button down ends a drag that never got its pointerup", () => {
  const p = page();
  p.mount();
  p.down("e", 900, 300);
  p.move(950, 300);
  p.move(1000, 300, { buttons: 0 });
  assert.strictEqual(p.root.userSelect, "");
  assert.deepStrictEqual(p.kept(), { w: 700 });
  assert.strictEqual(p.props.width, "700px");
});

test("pointercancel ends it too, and a second pointer's events are not the drag's", () => {
  const p = page();
  p.mount();
  p.down("e", 900, 300);
  p.listeners.pointermove({ clientX: 990, clientY: 300, pointerId: 2, buttons: 1 });
  assert.deepStrictEqual(p.props, {});
  p.listeners.pointercancel({ pointerId: 1 });
  assert.strictEqual(p.root.userSelect, "");
});

test("only a primary press on a grip starts a drag", () => {
  const p = page();
  p.mount();
  p.down("e", 900, 300, { button: 2 });
  assert.strictEqual(p.root.userSelect, "");
  p.listeners.pointerdown({ target: { closest: () => null }, button: 0, clientX: 1, clientY: 1, pointerId: 1, preventDefault() {} });
  assert.strictEqual(p.root.userSelect, "");
});

test("below 640px there is nothing to resize and no kept size is applied", () => {
  const p = page({ width: 390, stored: { w: 800, h: 500 } });
  p.mount();
  assert.deepStrictEqual(p.props, {}, "the phone sheet keeps its own classes");
  p.down("e", 300, 300);
  assert.strictEqual(p.root.userSelect, "", "no drag starts");
  assert.deepStrictEqual(p.kept(), { w: 800, h: 500 }, "the kept size is not lost");
});

test("narrowing the window below 640px lets go of the inline size, widening brings it back", () => {
  const p = page({ stored: { w: 800, h: 500 } });
  p.mount();
  assert.strictEqual(p.props.width, "800px");

  p.window.innerWidth = 500;
  p.winListeners.resize();
  assert.deepStrictEqual(p.props, {});

  p.window.innerWidth = 1280;
  p.winListeners.resize();
  assert.strictEqual(p.props.width, "800px");
  assert.strictEqual(p.props.height, "500px");
});

test("a patch strips the inline size and updated() puts it back", () => {
  const p = page({ stored: { w: 800, h: 500 } });
  const cx = p.mount();
  for (const k of Object.keys(p.props)) delete p.props[k]; // morphdom, from the server's style
  p.hook.updated.call(cx);
  assert.strictEqual(p.props.width, "800px");
  assert.strictEqual(p.props.height, "500px");
});

test("a patch with nothing kept leaves the server's style alone", () => {
  const p = page();
  const cx = p.mount();
  p.props["--pk-resizable-h"] = "70vh"; // what the server renders
  p.hook.updated.call(cx);
  assert.deepStrictEqual(p.props, { "--pk-resizable-h": "70vh" });

  // And letting go of a kept size removes only the hook's own properties.
  p.drag("s", [0, 400], [0, 440]);
  assert.strictEqual(p.props.height, "480px");
  p.dbl("s");
  assert.deepStrictEqual(p.props, { "--pk-resizable-h": "70vh" });
});

test("works when localStorage throws, and without a size key", () => {
  const p = page();
  p.window.localStorage.getItem = () => { throw new Error("denied"); };
  p.window.localStorage.setItem = () => { throw new Error("denied"); };
  p.mount();
  p.drag("e", [900, 300], [950, 300]);
  assert.strictEqual(p.props.width, "700px");

  const none = page({ attrs: { "data-size-key": "" } });
  none.mount();
  none.drag("e", [900, 300], [950, 300]);
  assert.deepStrictEqual(none.writes, []);
});

test("destroyed() takes away the window listener and the selection lock", () => {
  const p = page();
  const cx = p.mount();
  p.down("e", 900, 300);
  assert.ok(p.winListeners.resize);
  p.hook.destroyed.call(cx);
  assert.strictEqual(p.winListeners.resize, undefined);
  assert.strictEqual(p.root.userSelect, "");
});

test("a drag to exactly zero keeps the minimum and a short viewport wins over that minimum", () => {
  const p = page({ height: 200 });
  p.mount();
  p.drag("se", [600, 400], [300, 200]);
  assert.deepStrictEqual(p.kept(), { w: 320, h: 168 });
});

test("a second press leaves the first drag active and release restores the host selection style", () => {
  const p = page();
  p.root.userSelect = "text";
  p.mount();
  p.down("e", 900, 300);
  p.down("s", 100, 400, { pointerId: 2 });
  p.move(950, 300);
  p.up();
  assert.deepStrictEqual(p.kept(), { w: 700 });
  assert.strictEqual(p.root.userSelect, "text");
});

// ── The opt-ins of the media viewer's box ─────────────────────────────────

const VIEWER = {
  "data-min-width": "640",
  "data-min-height": "420",
  "data-min-viewport": "64rem",
  "data-important": "",
  "data-portrait": "top",
  "data-swallow-drag-click": "",
};

test("data-min-viewport: nothing is applied or dragged below it", () => {
  const p = page({ width: 900, attrs: VIEWER, stored: { w: 800, h: 500 } });
  p.mount();
  assert.deepStrictEqual(p.props, {}, "900px is a full-screen sheet for the viewer");
  p.down("e", 800, 300);
  assert.strictEqual(p.root.userSelect, "");

  p.window.innerWidth = 1024;
  p.winListeners.resize();
  assert.strictEqual(p.props.width, "800px");
});

test("data-important: the inline size is set with priority, so !important classes lose", () => {
  const p = page({ attrs: VIEWER, stored: { w: 800, h: 500 } });
  p.mount();
  assert.deepStrictEqual(p.priorities, {
    width: "important", "max-width": "important", height: "important", "max-height": "important",
  });

  const plain = page({ stored: { w: 800, h: 500 } });
  plain.mount();
  assert.deepStrictEqual(Object.values(plain.priorities), ["", "", "", ""], "a resizable modal is unchanged");
});

// ── A portrait window: the box hangs from its top edge ────────────────────

const portrait = (extra) => page(Object.assign({ width: 1100, height: 1500, boxW: 900, boxH: 800, attrs: VIEWER }, extra));

test("portrait: the bottom edge moves with the pointer, once: the top edge stays put", () => {
  const p = portrait();
  p.mount();
  p.drag("s", [500, 900], [500, 1100]);
  assert.strictEqual(p.props.height, "1000px"); // 800 + 200
  assert.strictEqual(p.props.width, undefined);
  assert.strictEqual(p.el.dataset.pkResized, "tall", "the content is told the height is the person's");

  p.boxH = 1000;
  p.drag("s", [500, 1100], [500, 1050]);
  assert.strictEqual(p.props.height, "950px", "and back");
});

test("portrait: the w grip resizes the width, kept apart from the landscape size", () => {
  const p = portrait({ stored: { w: 1000, h: 700 } });
  p.mount();
  assert.deepStrictEqual(p.props, {}, "the landscape size is not applied to a portrait window");

  p.drag("w", [100, 500], [120, 500]);
  assert.strictEqual(p.props.width, "860px"); // centred: both side edges move
  assert.strictEqual(p.props.height, undefined);
  assert.strictEqual(p.el.dataset.pkResized, "true", "no height of the person's");
  assert.deepStrictEqual(p.kept(":portrait"), { w: 860 });
  assert.deepStrictEqual(p.kept(), { w: 1000, h: 700 }, "the landscape size is untouched");
});

test("portrait: the bottom corners take both axes, left as right", () => {
  for (const [dir, to, w] of [["sw", [80, 950], 940], ["se", [80, 950], 860]]) {
    const p = portrait();
    p.mount();
    p.drag(dir, [100, 900], to);
    assert.strictEqual(p.props.width, w + "px", dir + " width");
    assert.strictEqual(p.props.height, "850px", dir + " height");
    assert.deepStrictEqual(p.kept(":portrait"), { w: w, h: 850 }, dir + " kept");
  }
});

test("portrait: the top corners take the width only, the n edge nothing", () => {
  for (const [dir, w] of [["nw", "940px"], ["ne", "860px"], ["n", undefined]]) {
    const p = portrait();
    p.mount();
    p.drag(dir, [100, 60], [80, 20]);
    assert.strictEqual(p.props.width, w, dir + " width");
    assert.strictEqual(p.props.height, undefined, dir + " height");
  }
});

test("portrait: no taller than the room under the box's top", () => {
  const p = portrait({ marginTop: 60 });
  p.mount();
  p.drag("s", [500, 900], [500, 2900]);
  assert.strictEqual(p.props.height, "1424px"); // 1500 - 60 - 16
  assert.deepStrictEqual(p.kept(":portrait"), { h: 1424 });
});

// The least height of a tall box is the stylesheet's (the picture plus the
// details' minimum): the hook keeps what is on screen, whatever the pull said.
test("portrait: what is kept is the height on screen, where the content holds the box taller", () => {
  const p = portrait({ contentMin: 760 });
  p.mount();
  p.drag("s", [500, 900], [500, 100]);
  assert.deepStrictEqual(p.kept(":portrait"), { h: 760 });
  assert.strictEqual(p.props.height, "760px", "the inline size is what was kept");
});

test("portrait: no ratchet, a drag down after a drag up shrinks the box again", () => {
  const p = portrait({ contentMin: 500, storedPortrait: { h: 420 } });
  p.mount();
  p.drag("s", [500, 900], [500, 1000]);
  assert.deepStrictEqual(p.kept(":portrait"), { h: 600 });
  p.drag("s", [500, 1000], [500, 900]);
  assert.deepStrictEqual(p.kept(":portrait"), { h: 500 });
});

test("portrait: a width drag leaves a kept height as it was, whatever is on screen", () => {
  const p = portrait({ contentMin: 760, storedPortrait: { h: 500 } });
  p.mount();
  p.drag("w", [100, 500], [120, 500]);
  assert.deepStrictEqual(p.kept(":portrait"), { w: 860, h: 500 });
});

test("a box removed in the middle of a drag keeps the pull, not its zero height", () => {
  const p = portrait();
  const cx = p.mount();
  p.down("s", 500, 900);
  p.move(500, 1000);
  p.gone = true;
  p.hook.destroyed.call(cx);
  assert.deepStrictEqual(p.kept(":portrait"), { h: 900 });
});

test("a landscape drag goes down to the box's minimum", () => {
  const p = page({ width: 1500, height: 1100, boxH: 800, attrs: VIEWER });
  p.mount();
  p.drag("s", [500, 900], [500, 100]);
  assert.strictEqual(p.props.height, "420px");
});

test("portrait: a vertical pull on a top corner keeps nothing, not even the width", () => {
  for (const dir of ["nw", "ne"]) {
    const p = portrait();
    p.mount();
    p.drag(dir, [100, 60], [102, 20]);
    assert.deepStrictEqual(p.props, {}, dir);
    assert.deepStrictEqual(p.writes, [], dir);
    assert.deepStrictEqual(p.events, [], dir);
  }
});

test("portrait: a sideways wobble on the bottom edge does not pin the height", () => {
  const p = portrait();
  p.mount();
  p.drag("s", [500, 900], [512, 902]);
  assert.deepStrictEqual(p.props, {});
  assert.deepStrictEqual(p.writes, []);
});

test("portrait: a corner takes an axis only once the pointer has travelled along it", () => {
  const p = portrait();
  p.mount();
  p.down("se", 900, 900);
  p.move(902, 950);
  assert.strictEqual(p.props.width, undefined, "2px sideways is no width");
  assert.strictEqual(p.props.height, "850px");
  p.move(910, 950);
  assert.strictEqual(p.props.width, "920px");
  p.move(900, 950);
  assert.strictEqual(p.props.width, "900px", "and back to where it began");
  p.up();
});

test("portrait: the heights kept are whole pixels under a fractional margin", () => {
  const p = portrait({ marginTop: 61.44 });
  p.mount();
  p.drag("s", [500, 900], [500, 2900]);
  assert.deepStrictEqual(p.kept(":portrait"), { h: 1423 });
});

test("a window resized without turning, in the middle of a drag, keeps the drag", () => {
  // Both orientations: the hook has to know which it was mounted in.
  for (const [width, height] of [[1100, 1500], [1500, 1100]]) {
    const p = page({ width, height, attrs: VIEWER, boxW: 900, boxH: 700 });
    p.mount();
    p.down("e", 900, 300);
    p.move(950, 300);
    p.turn(width + 10, height + 10);
    p.move(960, 300);
    p.up();
    assert.strictEqual(p.props.width, "1020px", width + "x" + height);
    assert.strictEqual(p.writes.length, 1, width + "x" + height);
  }
});

test("a square window is portrait, as CSS has it", () => {
  const p = page({ width: 1200, height: 1200, attrs: VIEWER, stored: { w: 1000 }, storedPortrait: { w: 800 } });
  p.mount();
  assert.strictEqual(p.props.width, "800px");
});

test("turning the window swaps one kept size for the other, whole", () => {
  const p = page({ width: 1500, height: 1100, attrs: VIEWER, stored: { w: 1200, h: 700 }, storedPortrait: { w: 800, h: 1200 } });
  p.mount();
  assert.strictEqual(p.props.width, "1200px");
  assert.strictEqual(p.props.height, "700px");
  assert.strictEqual(p.el.dataset.pkResized, "true", "side by side the content is as before");

  p.turn(1100, 1500);
  assert.strictEqual(p.props.width, "800px");
  assert.strictEqual(p.props.height, "1200px");
  assert.strictEqual(p.el.dataset.pkResized, "tall");

  p.turn(1500, 1100);
  assert.strictEqual(p.props.width, "1200px");
  assert.strictEqual(p.props.height, "700px");
});

test("turning to an orientation with nothing kept gives the box back to the server", () => {
  const p = page({ width: 1500, height: 1100, attrs: VIEWER, stored: { w: 1200, h: 700 } });
  p.mount();
  p.turn(1100, 1500);
  assert.deepStrictEqual(p.props, {});
  assert.strictEqual(p.el.dataset.pkResized, undefined);
});

test("a window turned in the middle of a drag drops it: nothing is kept for either orientation", () => {
  const p = page({ width: 1500, height: 1100, attrs: VIEWER, boxW: 900, boxH: 700 });
  p.mount();
  p.down("e", 900, 300);
  p.move(950, 300);
  p.turn(1100, 1500);
  assert.strictEqual(p.root.userSelect, "", "the drag is over");
  p.move(980, 300);
  p.up();
  assert.deepStrictEqual(p.writes, []);
  assert.deepStrictEqual(p.props, {});
});

test("a double click resets the size of the current orientation only", () => {
  const p = portrait({ stored: { w: 1000, h: 700 }, storedPortrait: { w: 800, h: 1200 } });
  p.mount();
  p.dbl("s");
  assert.strictEqual(p.kept(":portrait"), null);
  assert.deepStrictEqual(p.kept(), { w: 1000, h: 700 });
  assert.deepStrictEqual(p.props, {});
});

test("without data-portrait a portrait window is no different: a resizable modal is unchanged", () => {
  const p = page({ width: 1100, height: 1500 });
  p.mount();
  p.drag("se", [900, 600], [950, 630]);
  assert.strictEqual(p.props.width, "700px");
  assert.strictEqual(p.props.height, "460px"); // centred: twice the travel
  assert.strictEqual(p.el.dataset.pkResized, "true");
  assert.deepStrictEqual(p.kept(), { w: 700, h: 460 });
  assert.strictEqual(p.kept(":portrait"), null);
});

test("what is inside the box hears of a resize before the first change and after each one", () => {
  const p = page();
  p.mount();
  assert.deepStrictEqual(p.events, [], "mounting announces nothing");
  p.down("e", 900, 300);
  p.move(950, 300);
  p.move(960, 300);
  p.up();
  assert.deepStrictEqual(p.events, [
    ["pk:resizable-start", undefined],
    ["pk:resizable-change", "700px"],
    ["pk:resizable-change", "720px"],
  ]);

  p.events.length = 0;
  p.dbl("e");
  assert.deepStrictEqual(p.events, [
    ["pk:resizable-start", "720px"],
    ["pk:resizable-change", undefined],
  ]);
});

test("a press that barely moves announces nothing", () => {
  const p = page();
  p.mount();
  p.drag("e", [900, 300], [901, 300]);
  assert.deepStrictEqual(p.events, []);
});

test("data-swallow-drag-click: the click that follows a drag reaches nobody", () => {
  const p = page({ attrs: VIEWER });
  p.mount();
  p.down("e", 900, 300);
  p.move(950, 300);
  p.up();
  assert.ok(p.winCapture.click, "caught on the window before anything else sees it");
  const seen = [];
  p.winCapture.click({ stopPropagation: () => seen.push("stop"), preventDefault: () => seen.push("prevent") });
  assert.deepStrictEqual(seen, ["stop", "prevent"]);

  p.timers.forEach((fn) => fn());
  assert.strictEqual(p.winCapture.click, undefined, "only that one: the next click is the person's");
});

test("a real press before the timer has run drops the catcher: its click gets through", () => {
  // A busy page: the browser serves the queued press ahead of the 0 ms timer.
  const p = page({ attrs: VIEWER });
  p.mount();
  p.drag("e", [900, 300], [950, 300]);
  assert.ok(p.winCapture.click);

  p.winCapture.pointerdown({});
  assert.strictEqual(p.winCapture.click, undefined, "nothing is left to eat that press's click");
  assert.strictEqual(p.winCapture.pointerdown, undefined);
  assert.deepStrictEqual(p.cleared, [1], "and the timer is cancelled");
});

test("the timer takes both listeners away when no press comes first", () => {
  const p = page({ attrs: VIEWER });
  p.mount();
  p.drag("e", [900, 300], [950, 300]);
  p.timers.forEach((fn) => fn());
  assert.deepStrictEqual(p.winCapture, {});
});

test("no click is swallowed after a press that did not move, nor for a resizable modal", () => {
  const still = page({ attrs: VIEWER });
  still.mount();
  still.drag("e", [900, 300], [901, 300]);
  assert.strictEqual(still.winCapture.click, undefined);

  const modal = page();
  modal.mount();
  modal.drag("e", [900, 300], [950, 300]);
  assert.strictEqual(modal.winCapture.click, undefined);
});

test("a plain data-min-viewport is a pixel width", () => {
  const p = page({ width: 900, attrs: { "data-min-viewport": "1024" }, stored: { w: 800 } });
  p.mount();
  assert.deepStrictEqual(p.props, {});

  p.window.innerWidth = 1024;
  p.winListeners.resize();
  assert.strictEqual(p.props.width, "800px");
});

test("a rem data-min-viewport is a media query, so it moves with the browser's font as Tailwind's lg does", () => {
  const p = page({ width: 1100, rootFont: 20, attrs: VIEWER, stored: { w: 800, h: 500 } });
  p.mount();
  assert.deepStrictEqual(p.props, {}, "64rem is 1280px here: still the full-screen sheet");

  p.window.innerWidth = 1280;
  p.winListeners.resize();
  assert.strictEqual(p.props.width, "800px");
});

// ── Boxes inside boxes, and a box that outlives a reset ───────────────────

test("a grip drives and resets its own box only, not one around it", () => {
  // The media viewer's box inside a host's resizable modal: events bubble
  // from the inner grip through the outer box, which `contains` it.
  const outer = page({ stored: { w: 900, h: 600 } });
  const inner = page();
  outer.el.contains = () => true;
  outer.mount();
  inner.mount();

  const grip = inner.grips.e;
  const event = (extra) =>
    Object.assign({ target: { closest: () => grip }, button: 0, clientX: 900, clientY: 300, pointerId: 1, preventDefault() {} }, extra);
  const bubble = (type, extra) => {
    inner.listeners[type](event(extra));
    outer.listeners[type](event(extra));
  };

  bubble("pointerdown");
  bubble("pointermove", { clientX: 950, buttons: 1 });
  bubble("pointerup", { clientX: 950 });
  assert.strictEqual(inner.props.width, "700px");
  assert.strictEqual(outer.props.width, "900px", "the box around it did not move");
  assert.deepStrictEqual(outer.writes, []);

  bubble("dblclick");
  assert.strictEqual(inner.props.width, undefined, "the double click reset the inner box");
  assert.strictEqual(outer.props.width, "900px", "…and left the outer one its size");
  assert.deepStrictEqual(outer.writes, []);
});

// A second element sized from the same kept size and never replaced: what the
// media viewer's instant stand-in is to the viewer's box.
function standIn(p) {
  const props = {};
  const el = {
    props,
    dataset: {},
    getAttribute: p.el.getAttribute,
    style: { setProperty: (k, v) => (props[k] = v), removeProperty: (k) => delete props[k] },
  };
  el.open = () => p.sizing.apply(el, p.sizing.read(el));
  return el;
}

for (const [after, from, to, kept, gone] of [
  ["e", [900, 300], [950, 300], "width", "height"],
  ["s", [0, 400], [0, 440], "height", "width"],
]) {
  test("after a reset and a drag of one axis (" + after + "), the stand-in keeps nothing of the other", () => {
    const p = page();
    p.mount();
    const copy = standIn(p);

    p.drag("se", [900, 600], [950, 630]);
    copy.open();
    assert.deepStrictEqual(Object.keys(copy.props).sort(), ["height", "max-height", "max-width", "width"]);

    p.dbl("se"); // reset
    p.drag(after, from, to); // one side only
    copy.open();
    assert.deepStrictEqual(Object.keys(copy.props).sort(), [kept, "max-" + kept].sort(), "no stale " + gone);
    assert.strictEqual(copy.props[kept], p.props[kept], "the size the viewer's own box has");
  });
}

test("portrait: a no-op drag up against the content minimum leaves stored height untouched", () => {
  // With a smaller stored height held open by tall content (800px on screen):
  const held = portrait({ boxH: 800, contentMin: 800, storedPortrait: { h: 500 } });
  held.mount();
  held.drag("s", [500, 900], [500, 600]);
  assert.deepStrictEqual(held.kept(":portrait"), { h: 500 });
  assert.deepStrictEqual(held.writes, []);

  // With nothing stored yet:
  const fresh = portrait({ boxH: 800, contentMin: 800 });
  fresh.mount();
  fresh.drag("s", [500, 900], [500, 600]);
  assert.strictEqual(fresh.kept(":portrait"), null);
  assert.strictEqual(fresh.el.dataset.pkResized, undefined);
  assert.deepStrictEqual(fresh.writes, []);
});

test("swallowClick drops itself after the first click and on destroyed", () => {
  const p = page({ attrs: VIEWER });
  const cx = p.mount();
  p.drag("e", [900, 300], [950, 300]);
  assert.strictEqual(typeof p.winCapture.click, "function");
  let stopped = 0;
  p.winCapture.click({ stopPropagation() { stopped++; }, preventDefault() {} });
  assert.strictEqual(stopped, 1);
  assert.strictEqual(p.winCapture.click, undefined, "dropped immediately after swallowing one click");

  p.drag("e", [950, 300], [980, 300]);
  assert.strictEqual(typeof p.winCapture.click, "function");
  p.hook.destroyed.call(cx);
  assert.strictEqual(p.winCapture.click, undefined, "dropped on destroyed");
});

test("double-clicking an already unresized grip announces nothing and writes nothing", () => {
  const p = page();
  p.mount();
  p.dbl("e");
  assert.deepStrictEqual(p.events, []);
  assert.deepStrictEqual(p.writes, []);
});

test("narrowing below data-min-viewport cancels an active drag without writing", () => {
  const p = page({ width: 1280, attrs: VIEWER });
  p.mount();
  p.down("e", 900, 300);
  p.move(950, 300);
  p.window.innerWidth = 800;
  p.winListeners.resize();
  assert.strictEqual(p.root.userSelect, "");
  assert.deepStrictEqual(p.props, {});
  assert.deepStrictEqual(p.writes, []);
});

test("wide() falls back to innerWidth when window.matchMedia is absent", () => {
  const p = page({ width: 1024, attrs: VIEWER });
  delete p.window.matchMedia;
  assert.strictEqual(p.sizing.wide(p.el), true);
  p.window.innerWidth = 1023;
  assert.strictEqual(p.sizing.wide(p.el), false);
});

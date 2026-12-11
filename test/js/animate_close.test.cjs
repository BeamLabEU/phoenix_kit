"use strict";

// The animated open and close of <details data-pk-animate-close> (core's
// <.accordion>) in priv/static/assets/phoenix_kit.js: a summary click is
// prevented; an OPEN one shrinks to its summary and `open` goes after, a
// closed one gets `open` and grows from its summary to its full height.
// The DOM is stubbed; a real-browser run is in the handler's notes.
//
// Run: mix test.js

const test = require("node:test");
const assert = require("node:assert/strict");

const noop = () => {};

function stubElement() {
  return {
    style: {},
    dataset: {},
    classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
    setAttribute: noop,
    getAttribute: () => null,
    removeAttribute: noop,
    appendChild: noop,
    remove: noop,
    addEventListener: noop,
    removeEventListener: noop,
    querySelector: () => null,
    querySelectorAll: () => [],
  };
}

const appended = [];
let reduce = false;

global.document = {
  documentElement: stubElement(),
  head: Object.assign(stubElement(), { appendChild: (el) => appended.push(el) }),
  body: stubElement(),
  createElement: stubElement,
  createTextNode: () => ({}),
  getElementById: (id) => appended.find((el) => el.id === id) || null,
  querySelector: () => null,
  querySelectorAll: () => [],
  addEventListener: noop,
  removeEventListener: noop,
  readyState: "complete",
};

const storage = { getItem: () => null, setItem: noop, removeItem: noop, key: () => null, length: 0 };

global.window = {
  PhoenixKitHooks: {},
  addEventListener: noop,
  removeEventListener: noop,
  matchMedia: (q) => ({
    matches: q.indexOf("reduce") >= 0 && reduce,
    addEventListener: noop,
    removeEventListener: noop,
  }),
  getComputedStyle: () => ({
    boxSizing: "border-box",
    borderTopWidth: "1px",
    borderBottomWidth: "1px",
    paddingTop: "0px",
    paddingBottom: "0px",
  }),
  requestAnimationFrame: (fn) => fn(),
  localStorage: storage,
  sessionStorage: storage,
  location: { href: "http://localhost/", reload: noop },
  navigator: { userAgent: "node" },
  document: global.document,
  setTimeout,
  clearTimeout,
};

global.localStorage = storage;
global.sessionStorage = storage;

const { onAnimatedCloseClick, onAnimatedCloseToggle } = require("../../priv/static/assets/phoenix_kit.js");

function fakeAnimation(keyframes, timing) {
  return {
    keyframes,
    timing,
    cancelled: false,
    onfinish: null,
    cancel() { this.cancelled = true; },
  };
}

// <details data-pk-animate-close open><summary>…</summary><div>…</div></details>
function accordion({ open = true, optIn = true, withAnimate = true } = {}) {
  const attrs = new Map();
  if (optIn) attrs.set("data-pk-animate-close", "");
  const animations = [];

  const details = {
    tagName: "DETAILS",
    open,
    offsetHeight: 270,
    hasAttribute: (n) => attrs.has(n),
    setAttribute: (n, v) => attrs.set(n, v),
    removeAttribute: (n) => attrs.delete(n),
    getBoundingClientRect: () => ({ height: 270 }),
  };
  const summary = {
    tagName: "SUMMARY",
    parentElement: details,
    offsetHeight: 52,
    closest: (sel) => (sel === "summary" ? summary : null),
  };
  const content = { tagName: "DIV" };
  const control = {
    tagName: "BUTTON",
    closest: (sel) => (sel === "summary" ? summary : sel.indexOf("button") >= 0 ? control : null),
  };

  details.children = [summary, content];
  details.querySelector = (sel) => (sel === "summary" ? summary : null);
  if (withAnimate) {
    details.animate = (k, t) => { const a = fakeAnimation(k, t); a.el = "details"; animations.push(a); return a; };
    content.animate = (k, t) => { const a = fakeAnimation(k, t); a.el = "content"; animations.push(a); return a; };
  }

  return { details, summary, content, control, attrs, animations };
}

function click(target) {
  return {
    target,
    defaultPrevented: false,
    preventDefault() { this.defaultPrevented = true; },
  };
}

test("closing an open one animates first, then removes open", () => {
  reduce = false;
  const acc = accordion();
  const e = click(acc.summary);
  onAnimatedCloseClick(e);

  assert.equal(e.defaultPrevented, true, "the native toggle is held back");
  assert.equal(acc.details.open, true, "still open while it animates");
  assert.ok(acc.attrs.has("data-pk-closing"));

  const [shrink, fade] = acc.animations;
  assert.equal(shrink.el, "details");
  assert.deepEqual(shrink.keyframes.map((k) => k.height), ["270px", "54px"], "to the summary plus the borders");
  assert.ok(shrink.keyframes.every((k) => k.overflow === "hidden"), "clipped: nothing paints over what follows");
  assert.equal(shrink.timing.duration, 200, "daisyUI's opening duration");
  assert.equal(fade.el, "content");
  assert.deepEqual(fade.keyframes.map((k) => k.opacity), [1, 0]);

  shrink.onfinish();

  assert.equal(acc.details.open, false);
  assert.ok(acc.animations.every((a) => a.cancelled), "the held frames are let go");
  assert.equal(acc.attrs.has("data-pk-closing"), false);
  assert.ok(appended.some((el) => el.id === "pk-animate-close-style"), "the transitions-off rule is on the page");
});

test("prefers-reduced-motion closes natively, at once", () => {
  reduce = true;
  const acc = accordion();
  const e = click(acc.summary);
  onAnimatedCloseClick(e);
  reduce = false;

  assert.equal(e.defaultPrevented, false, "the browser's own toggle runs");
  assert.equal(acc.animations.length, 0);
});

test("keyboard: Enter/Space on the summary reach it as the same click, and animate", () => {
  // A summary's activation by keyboard is a click event with detail 0.
  const acc = accordion();
  const e = Object.assign(click(acc.summary), { detail: 0 });
  onAnimatedCloseClick(e);

  assert.equal(e.defaultPrevented, true);
  assert.equal(acc.animations.length, 2);
  acc.animations[0].onfinish();
  assert.equal(acc.details.open, false);
});

test("a click while it closes reopens it: nothing finishes behind the reader's back", () => {
  const acc = accordion();
  onAnimatedCloseClick(click(acc.summary));
  const shrink = acc.animations[0];

  const again = click(acc.summary);
  onAnimatedCloseClick(again);

  assert.equal(again.defaultPrevented, true, "the native toggle would close it at once");
  assert.equal(acc.details.open, true);
  assert.ok(shrink.cancelled);
  assert.equal(acc.attrs.has("data-pk-closing"), false);

  shrink.onfinish(); // a late finish of the cancelled run changes nothing
  assert.equal(acc.details.open, true);
  assert.ok(acc.attrs.has("data-pk-opening"), "it grows back instead of snapping");
});

test("opening a closed one: open at once, the <details> grows from its summary", () => {
  const acc = accordion({ open: false });
  const e = click(acc.summary);
  onAnimatedCloseClick(e);

  assert.equal(e.defaultPrevented, true, "the native toggle (daisyUI's own opening) is held back");
  assert.equal(acc.details.open, true, "open first, so the content can be measured and shown");
  assert.ok(acc.attrs.has("data-pk-opening"), "transitions off: daisyUI's opening can't play on top");

  const [grow, fade] = acc.animations;
  assert.deepEqual(grow.keyframes.map((k) => k.height), ["54px", "270px"], "from the summary to the full height");
  assert.ok(grow.keyframes.every((k) => k.overflow === "hidden"));
  assert.equal(grow.timing.duration, 200);
  assert.equal(grow.timing.easing, "ease");
  assert.deepEqual(fade.keyframes.map((k) => k.opacity), [0, 1]);

  // Our own `toggle` arrives: not a patch, the run goes on.
  onAnimatedCloseToggle({ target: acc.details });
  assert.equal(grow.cancelled, false);

  grow.onfinish();
  assert.ok(acc.animations.every((a) => a.cancelled), "the held frames are let go");
  assert.equal(acc.attrs.has("data-pk-opening"), false);
  assert.equal(acc.details.open, true);
});

test("prefers-reduced-motion opens natively", () => {
  reduce = true;
  const acc = accordion({ open: false });
  const e = click(acc.summary);
  onAnimatedCloseClick(e);
  reduce = false;
  assert.equal(e.defaultPrevented, false);
  assert.equal(acc.animations.length, 0);
  assert.equal(acc.details.open, false, "left to the browser");
});

test("a click mid-open reverses it: it closes from the height it reached", () => {
  const acc = accordion({ open: false });
  onAnimatedCloseClick(click(acc.summary));
  onAnimatedCloseToggle({ target: acc.details }); // our own toggle
  const grow = acc.animations[0];

  acc.details.getBoundingClientRect = () => ({ height: 120 }); // part-way
  const again = click(acc.summary);
  onAnimatedCloseClick(again);

  assert.equal(again.defaultPrevented, true);
  assert.ok(grow.cancelled);
  assert.equal(acc.attrs.has("data-pk-opening"), false);
  assert.ok(acc.attrs.has("data-pk-closing"));
  const shrink = acc.animations[2];
  assert.deepEqual(shrink.keyframes.map((k) => k.height), ["120px", "54px"]);
  grow.onfinish(); // a late finish of the cancelled run changes nothing
  assert.ok(acc.attrs.has("data-pk-closing"));
  shrink.onfinish();
  assert.equal(acc.details.open, false);
});

test("a click mid-close reverses it: it opens again from the height it reached", () => {
  const acc = accordion();
  onAnimatedCloseClick(click(acc.summary));
  const shrink = acc.animations[0];
  const again = click(acc.summary);
  // Read first where the close got to (150), then, cancelled, the full height.
  const measured = [];
  acc.details.getBoundingClientRect = () => { measured.push(1); return { height: measured.length === 1 ? 150 : 270 }; };
  onAnimatedCloseClick(again);

  assert.ok(shrink.cancelled);
  assert.equal(acc.details.open, true);
  const grow = acc.animations[2];
  assert.deepEqual(grow.keyframes.map((k) => k.height), ["150px", "270px"]);
  assert.deepEqual(acc.animations[3].keyframes.map((k) => k.opacity), [0, 1]);
});

test("a patch that closes it mid-open wins: the run stops, it stays closed", () => {
  const acc = accordion({ open: false });
  onAnimatedCloseClick(click(acc.summary));
  onAnimatedCloseToggle({ target: acc.details }); // our own toggle
  const grow = acc.animations[0];

  acc.details.open = false; // the server rendered it closed
  onAnimatedCloseToggle({ target: acc.details });

  assert.ok(grow.cancelled);
  assert.equal(acc.attrs.has("data-pk-opening"), false);
  grow.onfinish();
  assert.equal(acc.details.open, false);
});

test("without the attribute, a <details> keeps the native toggle", () => {
  const acc = accordion({ optIn: false });
  const e = click(acc.summary);
  onAnimatedCloseClick(e);
  assert.equal(e.defaultPrevented, false);
});

test("a control inside the summary, a click already prevented, or no Web Animations: native", () => {
  const inSummary = accordion();
  const onButton = click(inSummary.control);
  onAnimatedCloseClick(onButton);
  assert.equal(onButton.defaultPrevented, false);

  const prevented = accordion();
  const e = click(prevented.summary);
  e.defaultPrevented = true;
  onAnimatedCloseClick(e);
  assert.equal(prevented.animations.length, 0);

  const old = accordion({ withAnimate: false });
  const e2 = click(old.summary);
  onAnimatedCloseClick(e2);
  assert.equal(e2.defaultPrevented, false);
});

test("a patch that re-opens it mid-close wins: the finish does not close it", () => {
  const acc = accordion();
  onAnimatedCloseClick(click(acc.summary));
  const shrink = acc.animations[0];

  // The server closes and re-opens it (or only re-opens it): a `toggle` event
  // arrives while the close still runs, with the <details> open.
  acc.details.open = false;
  acc.details.open = true;
  onAnimatedCloseToggle({ target: acc.details });

  assert.ok(shrink.cancelled, "the close is called off");
  assert.equal(acc.attrs.has("data-pk-closing"), false);
  shrink.onfinish();
  assert.equal(acc.details.open, true);
});

test("a toggle to closed mid-close, or on a <details> not closing, changes nothing", () => {
  const acc = accordion();
  onAnimatedCloseClick(click(acc.summary));
  acc.details.open = false; // a patch closed it: the close only finishes early
  onAnimatedCloseToggle({ target: acc.details });
  assert.equal(acc.animations[0].cancelled, false);
  acc.animations[0].onfinish();
  assert.equal(acc.details.open, false);
  // Already closed: no toggle of its own is on the way, so none is expected
  // (an expected one would swallow the next patch's toggle).
  assert.ok(!acc.details.__pkOwnToggle);

  const idle = accordion();
  onAnimatedCloseToggle({ target: idle.details });
  assert.equal(idle.details.open, true);
});

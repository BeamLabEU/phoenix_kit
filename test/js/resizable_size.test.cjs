// Pins the size helper PkResizable shares with the media viewer's instant
// stand-in (phoenix_kit_admin.js), which reaches it through
// PhoenixKitInternals: the stand-in must open at the size the viewer will.
//
//   node --test test/js/resizable_size.test.cjs

const test = require("node:test");
const assert = require("node:assert/strict");
const { createEnv } = require("./support/pk_env.cjs");

function setup(opts) {
  const o = Object.assign({ width: 1440, height: 900, stored: null }, opts);
  const env = createEnv();
  env.window.matchMedia = (query) => ({
    matches: query === "(min-width: 64rem)" && env.window.innerWidth >= 1024,
  });
  env.load("phoenix_kit.js");
  env.window.innerWidth = o.width;
  env.window.innerHeight = o.height;
  env.window.localStorage.getItem = (k) =>
    k === "pk:resizable:media-viewer" && o.stored ? JSON.stringify(o.stored) : null;
  return env.window.PhoenixKitInternals.resizable;
}

function box(extra) {
  const attrs = Object.assign(
    {
      "data-size-key": "media-viewer",
      "data-min-width": "640",
      "data-min-height": "420",
      "data-min-viewport": "64rem",
      "data-important": "",
    },
    extra
  );
  const props = {};
  return {
    props,
    dataset: {},
    getAttribute: (n) => (n in attrs ? attrs[n] : null),
    style: {
      setProperty: (k, v, priority) => (props[k] = priority ? v + " !" + priority : v),
      removeProperty: (k) => delete props[k],
    },
  };
}

const show = (resizable, el) => resizable.apply(el, resizable.read(el));

test("the kept size, set with priority", () => {
  const el = box();
  show(setup({ stored: { w: 1000, h: 700 } }), el);
  assert.deepEqual(el.props, {
    width: "1000px !important",
    "max-width": "none !important",
    height: "700px !important",
    "max-height": "none !important",
  });
});

test("clamped to the box's minimum and to the window less its margin", () => {
  const small = box();
  show(setup({ stored: { w: 10, h: 10 } }), small);
  assert.equal(small.props.width, "640px !important");
  assert.equal(small.props.height, "420px !important");

  const big = box();
  show(setup({ stored: { w: 5000, h: 5000 } }), big);
  assert.equal(big.props.width, "1408px !important");
  assert.equal(big.props.height, "868px !important");
});

test("nothing below the box's minimum viewport", () => {
  const el = box();
  show(setup({ width: 1023, stored: { w: 800, h: 500 } }), el);
  assert.deepEqual(el.props, {});
});

test("a size forgotten since the box last showed it is taken off", () => {
  const el = box();
  show(setup({ stored: { w: 800, h: 500 } }), el);
  show(setup(), el);
  assert.deepEqual(el.props, {});
});

test("an axis the kept size no longer has is taken off", () => {
  const el = box();
  show(setup({ stored: { w: 800, h: 500 } }), el);
  show(setup({ stored: { w: 900 } }), el);
  assert.deepEqual(el.props, { width: "900px !important", "max-width": "none !important" });

  show(setup({ stored: { h: 600 } }), el);
  assert.deepEqual(el.props, { height: "600px !important", "max-height": "none !important" });
});

test("without data-important the properties are plain", () => {
  const resizable = setup({ stored: { w: 800 } });
  const el = box();
  const attrs = el.getAttribute;
  el.getAttribute = (n) => (n === "data-important" ? null : attrs(n));
  show(resizable, el);
  assert.equal(el.props.width, "800px");
});

"use strict";

// The folder pane's edge, dragged to set its width (#1093, `FolderExplorer`
// `resizable`). Two document listeners in phoenix_kit_admin.js: a press on the
// grip (`data-pk-pane-grip`) follows the pointer on the window, puts the width
// in hand on the wrapper (`data-pk-pane`) as `--pk-pane-w`, and on release
// runs the grip's `data-save` push with `phx-value-width`; a double click
// clears the property and saves 0 ("the default again").
//
//   node --test test/js/folder_pane_resize.test.cjs

const test = require("node:test");
const assert = require("node:assert/strict");
const { createEnv } = require("./support/pk_env.cjs");

const FACTS = { admin: { file: "admin-3.0.0-cafebabe.js", cdn: null } };
const SAVE = '[["push",{"event":"set_sidebar_width"}]]';

function page(opts) {
  opts = opts || {};
  const env = createEnv({ facts: FACTS });
  env.window.innerWidth = opts.innerWidth || 1600;
  env.load("phoenix_kit.js");
  env.load("phoenix_kit_admin.js");

  const execs = [];
  env.window.liveSocket = {
    execJS: (el, js) => execs.push({ js, width: el.getAttribute("phx-value-width") }),
  };

  const props = {};
  const holder = {
    style: {
      getPropertyValue: (k) => props[k] || "",
      setProperty: (k, v) => { props[k] = v; },
      removeProperty: (k) => { delete props[k]; },
    },
  };
  const pane = { getBoundingClientRect: () => ({ width: opts.startWidth || 240 }) };
  const grip = env.makeEl("div");
  const captures = { set: [], released: [] };
  grip.setPointerCapture = (id) => captures.set.push(id);
  grip.releasePointerCapture = (id) => captures.released.push(id);
  grip.setAttribute("data-min", "160");
  grip.setAttribute("data-max", "560");
  grip.setAttribute("data-save", SAVE);
  grip.parentElement = pane;
  grip.closest = (sel) => (sel === "[data-pk-pane-grip]" ? grip : sel === "[data-pk-pane]" ? holder : null);
  const elsewhere = { closest: () => null };

  const ev = (type, extra) => Object.assign({
    type, button: 0, pointerId: 1, clientX: 300, pointerType: "mouse",
    preventDefault() { this.defaultPrevented = true; },
  }, extra);

  return {
    env, grip, props, execs, elsewhere, captures,
    press: (target, extra) => { const e = ev("pointerdown", Object.assign({ target }, extra)); env.fireDocument("pointerdown", e); return e; },
    move: (clientX, extra) => env.window.dispatchEvent(ev("pointermove", Object.assign({ clientX }, extra))),
    release: (type, clientX, extra) => env.window.dispatchEvent(ev(type || "pointerup", Object.assign({ clientX: clientX == null ? 300 : clientX }, extra))),
    dblclick: (target) => env.fireDocument("dblclick", ev("dblclick", { target })),
  };
}

test("a drag sets the width in hand on the wrapper and saves it on release", () => {
  const p = page();
  const baseline = p.env.listenerCount("window", "pointermove");
  const e = p.press(p.grip);
  assert.equal(e.defaultPrevented, true, "no text selection while dragging");

  p.move(400);
  assert.equal(p.props["--pk-pane-w"], "340px");
  assert.deepEqual(p.execs, [], "nothing goes to the server before the release");

  p.release("pointerup", 400);
  assert.deepEqual(p.execs, [{ js: SAVE, width: "340" }]);
  assert.equal(p.props["--pk-pane-w"], "340px", "kept until the server renders the same width");
  assert.equal(p.env.listenerCount("window", "pointermove"), baseline, "the window listeners go with the release");
  assert.equal(p.env.listenerCount("window", "pointerup"), 0);
  assert.equal(p.env.listenerCount("window", "pointercancel"), 0);
});

test("the width stays within the grip's bounds and half the window", () => {
  const p = page({ innerWidth: 1000 });
  p.press(p.grip);
  p.move(5000);
  assert.equal(p.props["--pk-pane-w"], "500px", "half of a 1000px window, below data-max");
  p.move(-5000);
  assert.equal(p.props["--pk-pane-w"], "160px", "data-min");
  p.release("pointerup", -5000);
  assert.deepEqual(p.execs, [{ js: SAVE, width: "160" }]);
});

test("a press that does not move, a cancelled drag and another button save nothing", () => {
  const p = page();
  p.press(p.grip);
  p.release("pointerup", 300);
  assert.deepEqual(p.execs, []);

  p.press(p.grip);
  p.move(380);
  assert.equal(p.props["--pk-pane-w"], "320px");
  p.release("pointercancel", 380);
  assert.deepEqual(p.execs, []);
  assert.equal(p.props["--pk-pane-w"], undefined, "a cancelled drag puts the rendered width back");

  const e = p.press(p.grip, { button: 2 });
  assert.equal(e.defaultPrevented, undefined);
  assert.equal(p.env.listenerCount("window", "pointerup"), 0);

  const other = p.press(p.elsewhere);
  assert.equal(other.defaultPrevented, undefined, "a press anywhere else is not this listener's");
});

test("a double click puts the default back and tells the server 0", () => {
  const p = page();
  p.press(p.grip);
  p.move(420);
  p.release("pointerup", 420);
  assert.equal(p.props["--pk-pane-w"], "360px");

  p.dblclick(p.grip);
  assert.equal(p.props["--pk-pane-w"], undefined);
  assert.deepEqual(p.execs.at(-1), { js: SAVE, width: "0" });

  const before = p.execs.length;
  p.dblclick(p.elsewhere);
  assert.equal(p.execs.length, before);
});

test("without a LiveSocket the drag still resizes and saves nothing, without an error", () => {
  const p = page();
  delete p.env.window.liveSocket;
  p.press(p.grip);
  p.move(350);
  p.release("pointerup", 350);
  assert.equal(p.props["--pk-pane-w"], "290px");
  assert.deepEqual(p.env.errors, []);
});

test("captures the active pointer, ignores other pointers, and restores prior width on cancel", () => {
  const p = page({ startWidth: 320 });
  p.props["--pk-pane-w"] = "320px";

  p.press(p.grip, { pointerId: 7 });
  assert.deepEqual(p.captures.set, [7]);

  // A second pointer moving or lifting does not move or end this drag.
  p.move(500, { pointerId: 8 });
  assert.equal(p.props["--pk-pane-w"], "320px");
  p.release("pointerup", 500, { pointerId: 8 });
  assert.deepEqual(p.execs, []);
  assert.deepEqual(p.captures.released, []);

  // The active pointer moves, then cancels: restores the prior custom property.
  p.move(400, { pointerId: 7 });
  assert.equal(p.props["--pk-pane-w"], "420px");
  p.release("pointercancel", 400, { pointerId: 7 });
  assert.equal(p.props["--pk-pane-w"], "320px");
  assert.deepEqual(p.execs, []);
  assert.deepEqual(p.captures.released, [7]);
});

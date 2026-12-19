// The burn hook must not ask the server to overwrite the editor's ladder.
//
// The viewer opens on `small` and climbs `medium` → `large` → `original`,
// then draws the live shapes on top. Burning those slots draws every
// annotation a second time the next time the picture is opened. List rows
// read `thumbnail`; grid cards read `burned` (card-sized); the viewer opens
// on `burned_large`.
//
//   node --test test/js/annotation_burn.test.cjs

const fs = require("fs");
const path = require("path");
const assert = require("node:assert");
const { test } = require("node:test");

const SOURCE = path.join(__dirname, "..", "..", "priv", "static", "assets", "phoenix_kit_admin.js");
const src = fs.readFileSync(SOURCE, "utf8");

function burnSection() {
  const start = src.indexOf("// AnnotationBurn —");
  const end = src.indexOf("// EtcherTooltipActions");
  assert.ok(start !== -1 && end > start, "could not find the AnnotationBurn section");
  return src.slice(start, end);
}

const section = burnSection();

// Whole slot names, not substrings: `burned_large` is a burn slot, not the
// ladder's `large`.
function defaultSlots() {
  const m = section.match(/dataset\.burnVariants \|\| "([^"]*)"/);
  assert.ok(m, "could not find the default burnVariants");
  return m[1].split(",");
}

test("the default slots are the burn slots, not the viewer ladder", () => {
  assert.deepStrictEqual(defaultSlots(), ["thumbnail", "burned", "burned_large"]);
  for (const rung of ["small", "medium", "large", "original"]) {
    assert.ok(!defaultSlots().includes(rung), `the default must not burn \`${rung}\``);
  }
});

test("a stored burn is announced by slot, never by a client-built URL", () => {
  // The viewer reads the stored instance itself; the hook must not hand it a
  // URL or size to trust.
  const push = section.slice(section.indexOf('"burn_stored"'));
  const payload = push.slice(0, push.indexOf("});"));
  assert.match(payload, /variant: made\.variant/);
  assert.doesNotMatch(payload, /url:|width:|height:/);
});

test("the burn is composed from this picture, and names the original it used", () => {
  assert.match(section, /body\.append\("source_version", sourceVersion\)/);
  assert.doesNotMatch(section, /document\.querySelector\('\[phx-hook="FrescoCanvas"\]'\)/);
  assert.doesNotMatch(section, /document\.querySelector\("\[data-sources\]"\)/);
});

test("a session-end during an in-flight burn keeps the plan taken while the overlay is still there", () => {
  assert.match(section, /if \(this\._running\) \{\s*this\._pending = pending;/);
  assert.match(section, /var next = self\._pending;\s*self\._pending = null;\s*if \(next\) self\._start\(next\);/);
});

// Review of #848: closing the viewer called burnIfChanged whatever the viewer
// was allowed to do, so a readonly MediaBrowser (can_annotate: false) still
// composed and POSTed a burn on the way out.
test("a viewer that cannot draw never burns", () => {
  const start = section.indexOf("burnIfChanged() {");
  assert.ok(start !== -1, "could not find burnIfChanged");
  const body = section.slice(start, section.indexOf("var now = this._signature();", start));
  assert.match(body, /dataset\.canAnnotate !== "true"\) return;/);
});

function sliceFn(name) {
  const start = src.indexOf("function " + name + "(");
  assert.ok(start !== -1, "could not find " + name);
  let i = src.indexOf("{", start);
  let depth = 0;
  for (; i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}") {
      depth--;
      if (depth === 0) return src.slice(start, i + 1);
    }
  }
  throw new Error("unclosed " + name);
}

const affine = new Function(
  sliceFn("burnViewAffine") + "\n" +
  sliceFn("burnSvgMatrix") + "\n" +
  "return { burnViewAffine, burnSvgMatrix };"
)();

test("a quarter turn still produces an affine, and the matrix carries the rotation", () => {
  // 90°: image +X points down the screen. The old X-only delta was 0 and
  // burnCapturePlan returned null, so a rotated picture never burned.
  const rect = { left: 10, top: 20 };
  const p0 = { x: 50, y: 80 };
  const ax = affine.burnViewAffine(p0, { x: 50, y: 1080 }, { x: -950, y: 80 }, rect);
  assert.ok(ax, "a 90° view must still burn");
  assert.ok(Math.abs(ax.s - 1) < 1e-9);
  assert.ok(Math.abs(ax.cos) < 1e-9);
  assert.ok(Math.abs(ax.sin - 1) < 1e-9);
  assert.deepStrictEqual(
    affine.burnSvgMatrix(ax, 1, 0, 0).map((n) => Math.round(n * 1e6) / 1e6),
    [0, -1, 1, 0, -60, 40]
  );
});

test("an unrotated view keeps the axis-aligned matrix", () => {
  const ax = affine.burnViewAffine(
    { x: 0, y: 0 }, { x: 1000, y: 0 }, { x: 0, y: 1000 }, { left: 0, top: 0 }
  );
  assert.deepStrictEqual(
    affine.burnSvgMatrix(ax, 2, 0, 0).map((n) => n === 0 ? 0 : n),
    [2, 0, 0, 2, 0, 0]
  );
});

test("stepping to the next file burns while the overlay is still mounted", () => {
  assert.match(section, /phx-click="step_viewer"/);
  assert.match(section, /e\.key === "ArrowLeft" \|\| e\.key === "ArrowRight"/);
  assert.match(section, /if \(closing \|\| stepping\) self\.burnIfChanged\(\)/);
});

// The canvas is the picture plus the ink the copy keeps. Measured by shape
// groups, a dimension's label group reached up to the overlay's origin (its
// 0×0 leader sits there), and burning in live mode returned a landscape photo
// as a portrait, squeezed under a blank band as tall as the viewer's margin.
// Chrome — handles, a shape still being drawn — is cut from the copy, so it
// must not stretch the canvas either.
const bounds = new Function(
  "BURN_CHROME",
  sliceFn("burnIsChrome") + "\n" +
  sliceFn("burnInkBounds") + "\n" +
  "return { burnIsChrome, burnInkBounds };"
)([".etcher-handle", ".is-draft"]);

// A stand-in element: `classes` is its own class list plus its ancestors'.
function fakeEl(box, classes, hasChildren) {
  return {
    firstElementChild: hasChildren ? {} : null,
    closest: (sel) => classes.includes(sel.slice(1)) ? {} : null,
    getBoundingClientRect: () => ({
      left: box[0], top: box[1], right: box[2], bottom: box[3],
      width: box[2] - box[0], height: box[3] - box[1]
    })
  };
}

const same = (x, y) => ({ x, y });

test("a label group reaching the overlay's origin through an empty leader does not stretch the canvas", () => {
  // Viewer 783×649 over a 783×427 picture: the overlay's origin is 111px above it.
  const toImage = (x, y) => ({ x, y: y - 111 });
  const labelGroup = fakeEl([0, 0, 522, 535], ["etcher-shape"], true);
  const emptyLeader = fakeEl([0, 0, 0, 0], ["etcher-shape"]);
  const labelText = fakeEl([400, 300, 460, 330], ["etcher-shape"]);
  assert.deepStrictEqual(
    bounds.burnInkBounds([labelGroup, emptyLeader, labelText], toImage, 783, 427),
    { minX: 0, minY: 0, maxX: 783, maxY: 427 }
  );
});

test("a shape still being drawn does not stretch the canvas", () => {
  const draftAbove = fakeEl([100, -1200, 300, -1100], ["etcher-shape", "is-draft"]);
  assert.deepStrictEqual(
    bounds.burnInkBounds([draftAbove], same, 1408, 768),
    { minX: 0, minY: 0, maxX: 1408, maxY: 768 }
  );
});

test("handles inside a shape do not stretch the canvas, and a group is measured by its leaves", () => {
  const group = fakeEl([-500, -500, 2000, 2000], ["etcher-shape"], true);
  const handle = fakeEl([1400, 760, 1500, 900], ["etcher-handle", "etcher-shape"]);
  const stroke = fakeEl([10, 10, 200, 20], ["etcher-shape"]);
  assert.deepStrictEqual(
    bounds.burnInkBounds([group, handle, stroke], same, 1408, 768),
    { minX: 0, minY: 0, maxX: 1408, maxY: 768 }
  );
});

test("ink drawn past the edge of the picture still widens the canvas", () => {
  const arrowInFromTheMargin = fakeEl([-80, 300, 40, 320], ["etcher-shape"]);
  const noteBelow = fakeEl([200, 760, 400, 840], ["etcher-shape"]);
  assert.deepStrictEqual(
    bounds.burnInkBounds([arrowInFromTheMargin, noteBelow], same, 1408, 768),
    { minX: -80, minY: 0, maxX: 1408, maxY: 840 }
  );
});

test("a straight line — one side 0, the other not — is ink and widens the canvas", () => {
  // Only a true point (0×0) is skipped: a vertical dimension line has no
  // width and a horizontal one no height, and both are drawn.
  const verticalLineAbove = fakeEl([300, -200, 300, -40], ["etcher-shape"]);
  const horizontalLineRight = fakeEl([1450, 500, 1600, 500], ["etcher-shape"]);
  assert.deepStrictEqual(
    bounds.burnInkBounds([verticalLineAbove, horizontalLineRight], same, 1408, 768),
    { minX: 0, minY: -200, maxX: 1600, maxY: 768 }
  );
});

// Reported from the field: open a label, type nothing, close the popup —
// and the burned copy showed the input box (placeholder, borders and all)
// where the label would have gone. The editor is a <foreignObject> with a
// live <textarea>, and closing/stepping burns in capture phase, before
// Etcher's own click-outside commit can take it down — so the burn must
// treat it as chrome.
test("the inline label editor is chrome: stripped from the copy, never measured", () => {
  const m = src.match(/var BURN_CHROME = \[([^\]]*)\]/);
  assert.ok(m, "could not find BURN_CHROME");
  const chrome = m[1].match(/"[^"]+"/g).map((s) => s.slice(1, -1));

  assert.ok(chrome.includes(".etcher-text-editor"),
    "a burn taken mid-edit must not render the label editor's input box into the copy");

  // Through burnInkBounds with the REAL chrome list: an editor hanging
  // past the picture's edge must not stretch the canvas either.
  const realBounds = new Function(
    "BURN_CHROME",
    sliceFn("burnIsChrome") + "\n" + sliceFn("burnInkBounds") + "\n" +
    "return { burnInkBounds };"
  )(chrome);

  const editorPastTheEdge = fakeEl([900, 500, 1900, 560], ["etcher-shape", "etcher-text-editor"]);
  assert.deepStrictEqual(
    realBounds.burnInkBounds([editorPastTheEdge], same, 1408, 768),
    { minX: 0, minY: 0, maxX: 1408, maxY: 768 }
  );
});

test("burnCapturePlan sizes the canvas with burnInkBounds over shapes and their descendants", () => {
  const plan = sliceFn("burnCapturePlan");
  assert.match(plan, /burnInkBounds\(\s*svg\.querySelectorAll\("\.etcher-shape, \.etcher-shape \*"\)/);
  assert.doesNotMatch(plan, /svg\.querySelectorAll\("\.etcher-shape"\)\.forEach/);
});

// ── what counts as a change ───────────────────────────────────────────────
//
// Reported from the field: draw on a clean picture and it burns; come
// back, rub the shape out, leave, and nothing is burned at all — the copy
// on file keeps the markup and the card keeps showing it. An empty board
// signs as `""`, which is falsy, and the guard for "Etcher has not
// hydrated yet" tested truthiness — so the one edit that empties a board
// was read as the layer not being there, and the rule that decides what
// an empty board means could never be reached.

function lift(head, tail) {
  const start = src.indexOf(head);
  assert.ok(start !== -1, `could not find ${head}`);
  const end = src.indexOf(tail, start);
  assert.ok(end > start, `could not find the end of ${head}`);
  return src.slice(start, end + tail.length);
}

// The method under test, with the two module-scope helpers it reaches for:
// the real hash (so an empty board's fingerprint is the real one) and a
// stub plan, because there is no picture here to compose.
function burnHook(state) {
  const planned = { taken: 0 };
  // eslint-disable-next-line no-unused-vars
  const burnCapturePlan = () => { planned.taken += 1; return { stub: true }; };
  // eslint-disable-next-line no-unused-vars
  const burnHashSrc = lift("  function burnHash(str) {", "\n  }");
  eval(burnHashSrc);

  const body = lift("    burnIfChanged() {", "\n    },");
  // `burnIfChanged() { … },` → `function () { … }`
  const fn = eval("(function " + body.slice("    burnIfChanged".length, -1) + ")");

  const started = [];
  const hook = Object.assign({
    _uuid: "file-1",
    _burned: null,
    _running: false,
    _pending: null,
    // `canAnnotate` because a viewer that cannot draw never burns (//848);
    // these cases are all about a viewer that can.
    el: { dataset: { sourceVersion: "v1", canAnnotate: "true" } },
    _host() { return { stub: "canvas" }; },
    _signature() { return state.signature; },
    _start(pending) { started.push(pending); },
    burnIfChanged: fn
  }, state.hook || {});

  hook.burnIfChanged();
  return { started, planned };
}

test("rubbing out the last shape is a change, and burns a clean copy", () => {
  const { started } = burnHook({ signature: "", hook: { _burned: "a1b2c3" } });

  assert.strictEqual(started.length, 1,
    "an empty board with a burn on file must render the clean picture");
  assert.match(started[0].fingerprint, /^[0-9a-f]+$/,
    "and the empty board gets a real fingerprint of its own, so the next " +
    "visit knows the stored copy is already clean");
  assert.notStrictEqual(started[0].fingerprint, "a1b2c3");
});

test("a picture with no markup, opened and closed, burns nothing", () => {
  const { started, planned } = burnHook({ signature: "", hook: { _burned: null } });

  assert.strictEqual(started.length, 0);
  assert.strictEqual(planned.taken, 0, "and it does not even compose one");
});

test("a board that has not hydrated yet is not an empty board", () => {
  // `null` from `_signature` means the layer is not there to ask. Burning
  // on it would render a picture whose shapes have not loaded.
  assert.strictEqual(burnHook({ signature: null, hook: { _burned: "a1" } }).started.length, 0);
});

test("a drawing that matches the copy on file is left alone", () => {
  const sig = "[\"u1\",\"rect\"]";
  const { started } = burnHook({ signature: sig, hook: { _burned: null } });
  const fingerprint = started[0].fingerprint;

  assert.strictEqual(
    burnHook({ signature: sig, hook: { _burned: fingerprint } }).started.length, 0,
    "same drawing, same fingerprint, nothing to do");
  assert.strictEqual(
    burnHook({ signature: sig + "more", hook: { _burned: fingerprint } }).started.length, 1,
    "…and a drawing that differs by anything at all is burned");
});

// ── the eye ───────────────────────────────────────────────────────────────
//
// Hide the etchings and see the clean original. The burned picture IS the
// markup — baked into the bitmap — so the eye cannot be a client-side
// visibility flip there: it asks the server to swap the canvas instead.
// From the editor the same press also ends the session.

test("the eye is on every surface of ours; only a read-only live layer is left to Etcher", () => {
  // The hook bows out exactly once: a read-only live layer (no burn to
  // show, nothing to edit), where Etcher's own :visibility eye does the
  // job. Everywhere else the eye appends unconditionally — no canAnnotate
  // gate on the button itself, because seeing the picture under the
  // markup is a viewing affordance, not an editing one.
  assert.match(section, /if \(!burned && !hidden && !canAnnotate\) return;/);
  assert.match(section, /this\._eyeButton = handle\.appendNavButton\(\s*hidden \? eyeSlash : eye,\s*hidden \? "Show annotations" : "Hide annotations"/);
});

test("the eye pressed in the editor composes the burn before the canvas is replaced", () => {
  // Same capture discipline as _onMode and _onClosing: the overlay being
  // composed from is destroyed by the swap the push triggers, so the
  // composition must come first, and only the editor needs it.
  assert.match(section,
    /if \(!burned && !hidden\) self\.burnIfChanged\(\);\s*self\.pushEventTo\(self\.el, "toggle_etchings", \{\}\);/);
});

test("the eye reads its state from the assigns, and nothing of it is persisted", () => {
  // `hidden` comes from the server's assign, pushed back down — the state
  // lives in the LiveComponent for the length of the open and nowhere else.
  assert.match(section, /var hidden = this\.el\.dataset\.etchingsHidden === "true";/);
  // The one storage read is the pencil's (Etcher's memory of Annotate for
  // next/previous), never the eye's, and nothing here writes.
  const start = section.indexOf("// Etcher's `mode_memory` for this viewer");
  assert.ok(start !== -1 && start < section.indexOf("_annotateRemembered() {"));
  const rest = section.slice(0, start) + section.slice(section.indexOf("\n    },", start));
  assert.doesNotMatch(rest, /localStorage|sessionStorage/,
    "the eye must never be persisted — every open starts with the markup showing");
  assert.doesNotMatch(section, /setItem|removeItem/);
});

test("the pencil is offered from both finished pictures, to annotators only", () => {
  assert.match(section, /if \(\(burned \|\| hidden\) && canAnnotate\) \{/);
});

test("the eye is cleaned up with the pencil when the rail is replaced, and on teardown", () => {
  assert.match(section, /if \(this\._eyeButton\) \{\s*try \{ this\._eyeButton\(\); \} catch \(_\) \{\}\s*this\._eyeButton = null;/);
  assert.match(section, /\[this\._modeButton, this\._pencilButton, this\._eyeButton\]\.forEach/);
});

test("the same drawing is not burned twice over one session end", () => {
  // Turning Etcher off ends the session once, but the canvas swap that
  // follows tears the layer down, and a teardown turns the mode off
  // again. That second end arrives before the upload has answered, while
  // `_burned` still names the old copy — and it composed and uploaded the
  // whole picture a second time.
  const sig = "[\"u1\",\"rect\"]";
  const first = burnHook({ signature: sig, hook: { _burned: null } });
  assert.strictEqual(first.started.length, 1);

  const again = burnHook({
    signature: sig,
    hook: { _burned: null, _running: true, _inFlight: first.started[0].fingerprint }
  });
  assert.strictEqual(again.started.length, 0, "the one on the wire counts as done");
  assert.strictEqual(again.planned.taken, 0, "and nothing is composed for it");

  // A drawing that changed WHILE a burn was uploading is still queued —
  // that is what the queue is for.
  const changed = burnHook({
    signature: sig + "more",
    hook: { _burned: null, _running: true, _inFlight: first.started[0].fingerprint,
            _start(p) { this.queued = p; } }
  });
  assert.strictEqual(changed.planned.taken, 1, "it takes the plan while the overlay is there");
});

test("a selected shape's fading look is not read mid-fade: transitions are off for the read", () => {
  // A text's selection box eases its stroke out over 120ms. Removing the
  // selected class and reading styles in the same frame read the first
  // frame of that fade — the blue box — and a text selected when the
  // session ended was stored with it drawn round it.
  const plan = src.slice(src.indexOf("function burnCapturePlan"), src.indexOf("svgText: new XMLSerializer()"));
  const still = plan.indexOf('svg.classList.add("pk-burn-still")');
  const suspend = plan.indexOf('svg.querySelectorAll("." + BURN_STATE.join(", ."))');
  const read = plan.indexOf("getComputedStyle(live[i])");
  const off = plan.indexOf('svg.classList.remove("pk-burn-still")');
  assert.ok(still > -1 && suspend > still, "transitions go off before the looks are suspended");
  assert.ok(read > suspend && off > read, "and stay off until the styles are read");
  assert.match(plan, /\.pk-burn-still, \.pk-burn-still \* \{ transition: none !important; \}/);
  assert.match(plan, /if \(stillStyle\.parentNode\) stillStyle\.parentNode\.removeChild\(stillStyle\);/,
    "the rule does not outlive the read");
});

for (const stage of ["clone", "styles"]) {
  test(`capture restores the live selection and removes its style when ${stage} throws`, () => {
    const failure = new Error(`failed to read ${stage}`);
    const classList = (...names) => {
      const classes = new Set(names);
      return {
        add: (name) => classes.add(name),
        remove: (name) => classes.delete(name),
        contains: (name) => classes.has(name)
      };
    };
    const shape = { classList: classList("is-selected", "is-hovered") };
    const copy = { setAttribute() {}, removeAttribute() {} };
    const svg = {
      classList: classList(),
      querySelectorAll: (selector) => selector === ".etcher-shape, .etcher-shape *" ? [] : [shape],
      cloneNode() {
        if (stage === "clone") throw failure;
        return { ...copy, querySelectorAll: () => [copy] };
      }
    };
    const head = {
      children: new Set(),
      appendChild(el) { this.children.add(el); el.parentNode = this; },
      removeChild(el) { this.children.delete(el); el.parentNode = null; }
    };
    const document = { head, createElement: () => ({}) };
    const image = {
      dataset: { canvasWidth: "120", canvasHeight: "60" },
      naturalWidth: 120,
      getAttribute: () => "/picture.png"
    };
    const host = {
      id: "viewer",
      querySelector: (selector) => selector === "img[data-fresco-canvas-img]" ? image : svg,
      closest: () => null,
      getBoundingClientRect: () => ({ left: 0, top: 0 })
    };
    const capture = new Function(
      "adoptStyle", "window", "document", "getComputedStyle", "BURN_STATE", "BURN_STYLE_PROPS",
      "burnViewAffine", "burnInkBounds",
      sliceFn("burnCapturePlan") + "\nreturn burnCapturePlan;"
    )(
      // The bundle's CSP stamp for a style it creates; nothing to stamp here.
      () => {},
      { Fresco: { viewerFor: () => ({ imageToScreen: (p) => p }) } },
      document,
      (el) => {
        assert.strictEqual(head.children.size, 1, "transitions are disabled during capture");
        assert.ok(!shape.classList.contains("is-selected"));
        if (el === shape) throw failure;
        return { getPropertyValue: () => "black" };
      },
      ["is-selected", "is-hovered"], ["fill"],
      () => ({ s: 1 }),
      () => ({ minX: 0, minY: 0, maxX: 120, maxY: 60 })
    );

    assert.throws(() => capture(host), (error) => error === failure);
    assert.ok(shape.classList.contains("is-selected"));
    assert.ok(shape.classList.contains("is-hovered"));
    assert.ok(!svg.classList.contains("pk-burn-still"));
    assert.strictEqual(head.children.size, 0);
  });
}

test("the burn's format comes from the page, and only a JPEG gets a background sheet", () => {
  assert.ok(section.includes('plan.format = this.el.dataset.burnFormat || "jpeg";'));
  assert.match(section, /if \(format === "jpeg"\) \{\s*ctx\.fillStyle = plan\.background;\s*ctx\.fillRect/,
    "PNG, WebP and the GIF markup keep what the picture doesn't cover see-through");
  assert.ok(section.includes('format === "jpeg" ? "image/jpeg" : format === "webp" ? "image/webp" : "image/png"'));
});

test("an animation's burn is the markup alone, with the picture's place sent alongside", () => {
  assert.ok(section.includes('var markupOnly = format === "gif";'));
  assert.ok(section.includes("if (markupOnly) { compose(null); return; }"), "the picture is never drawn into it");
  for (const k of ["canvas_w", "canvas_h", "picture_x", "picture_y", "picture_w", "picture_h"]) {
    assert.ok(section.includes(`body.append("${k}"`), k);
  }
});

test("rubbing out the last shape re-renders the clean picture whenever a burn is on file", () => {
  assert.ok(section.includes('if (now === "" && !this._burned && this.el.dataset.hasBurn !== "true") return;'),
    "an empty board skips only when there is no burn — by fingerprint or by the page's own word");
});

test("a burn is never composed bigger than the picture itself", () => {
  assert.ok(/sourceWidth = Math\.min\(sourceWidth, W\);\s*var k = sourceWidth \/ W;/.test(section),
    "the ladder's nominal widths cannot upscale a small picture");
});

// Next/previous remounts the viewer. A picture with a burn opens on the
// burned copy, where Etcher is not even loaded; the tab's memory of Annotate
// (Etcher's `mode_memory`, sessionStorage `etcher:mode:<name>`) brings it
// straight back to drawing, as the pencil does.
function annotateRemembered(store, name) {
  const start = section.indexOf("_annotateRemembered() {");
  assert.ok(start !== -1, "could not find _annotateRemembered");
  const body = section.slice(section.indexOf("{", start) + 1, section.indexOf("\n    },", start));
  const fn = new Function("window", body);
  return fn.call({ el: { dataset: { modeMemory: name } } }, { sessionStorage: store });
}

test("the tab's memory of Annotate is Etcher's key, per viewer", () => {
  const data = { "etcher:mode:media-viewer": "annotate" };
  const store = { getItem: (k) => (k in data ? data[k] : null) };
  assert.strictEqual(annotateRemembered(store, "media-viewer"), true);
  assert.strictEqual(annotateRemembered(store, "other-viewer"), false);
  assert.strictEqual(annotateRemembered(store, undefined), false, "no name: nothing remembered");
  const denied = { getItem() { throw new Error("denied"); } };
  assert.strictEqual(annotateRemembered(denied, "media-viewer"), false, "no storage: View");
});

test("remembered Annotate on the burned copy asks for the live layer, to annotators only", () => {
  const start = section.indexOf("mounted() {");
  const mounted = section.slice(start, section.indexOf("\n    },", start));
  assert.match(mounted,
    /\} else if \(this\.el\.dataset\.burnMode === "true" && this\.el\.dataset\.canAnnotate === "true" &&\s*this\._annotateRemembered\(\)\) \{[\s\S]*?this\.pushEventTo\(this\.el, "toggle_burn_mode", \{ annotate: true \}\);/);
  // Not on every update: only a fresh viewer (a new picture) asks.
  const updStart = section.indexOf("updated() {");
  const updated = section.slice(updStart, section.indexOf("\n    },", updStart));
  assert.doesNotMatch(updated, /_annotateRemembered/);
});

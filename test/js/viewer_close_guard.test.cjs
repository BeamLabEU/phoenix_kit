"use strict";

// The media viewer asks before an accidental leave takes what a person typed
// and did not save: title / alt / description / tags, a comment, a reply, a
// comment being edited, the annotation reply popover. Both viewers (the media
// browser's `.modal-open` one and the lightbox `<dialog>`) opt in with
// `data-close-guard="ask"` and render core's `<.close_ask>` beside them.
//
// The SHIPPED code runs here — the guard block and the viewer hooks of
// phoenix_kit_admin.js, plus phoenix_kit.js's own class-modal guard, which
// shares the page with them — over a small DOM that dispatches events in the
// browser's order (window capture first).
//
//   node --test test/js/viewer_close_guard.test.cjs

const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const assets = path.join(__dirname, "..", "..", "priv", "static", "assets");
const admin = fs.readFileSync(path.join(assets, "phoenix_kit_admin.js"), "utf8");
const core = fs.readFileSync(path.join(assets, "phoenix_kit.js"), "utf8");

function between(src, from, to) {
  const start = src.indexOf(from);
  assert.notEqual(start, -1, "could not find " + from);
  const end = src.indexOf(to, start);
  assert.notEqual(end, -1, "could not find " + to);
  return src.slice(start, end);
}

const hookSource = (name) =>
  between(admin, "  window.PhoenixKitAdminHooks." + name + " = {", "\n  };") + "\n  };\n";

// ── A small DOM ───────────────────────────────────────────────────────────

function compound(node, selector) {
  const parts = selector.match(/:not\(\.[\w-]+\)|\[[^\]]+\]|\.[\w-]+|^[\w-]+/g) || [];
  assert.equal(parts.join(""), selector, "selector the fake DOM cannot read: " + selector);
  return parts.every((part) => {
    if (part.startsWith(":not(")) return !node.classes().includes(part.slice(6, -1));
    if (part.startsWith(".")) return node.classes().includes(part.slice(1));
    if (part.startsWith("[")) {
      const [name, value] = part.slice(1, -1).split("=");
      if (!node.hasAttribute(name)) return false;
      return value === undefined || node.getAttribute(name) === value.replace(/^"|"$/g, "");
    }
    return node.tagName === part.toUpperCase();
  });
}

function matchesOne(node, selector) {
  const steps = selector.trim().split(/\s+/);
  if (!compound(node, steps.pop())) return false;
  let up = node.parentElement;
  while (steps.length) {
    while (up && !compound(up, steps[steps.length - 1])) up = up.parentElement;
    if (!up) return false;
    steps.pop();
    up = up.parentElement;
  }
  return true;
}

function listeners() {
  const map = {};
  return {
    add(type, fn, capture) {
      (map[type] = map[type] || []).push({ fn, capture: capture === true || !!(capture && capture.capture) });
    },
    remove(type, fn) { map[type] = (map[type] || []).filter((l) => l.fn !== fn); },
    of: (type) => (map[type] || []).slice(),
  };
}

function page() {
  const win = { listeners: listeners() };
  const doc = { listeners: listeners() };
  [win, doc].forEach((t) => {
    t.addEventListener = (type, fn, capture) => t.listeners.add(type, fn, capture);
    t.removeEventListener = (type, fn) => t.listeners.remove(type, fn);
  });

  function dispatch(target, type, init) {
    const e = Object.assign({
      type, target, key: undefined, isTrusted: true, defaultPrevented: false,
      stopped: false, halted: false, button: 0,
      preventDefault() { this.defaultPrevented = true; },
      stopPropagation() { this.stopped = true; },
      stopImmediatePropagation() { this.stopped = true; this.halted = true; },
    }, init);
    const chain = [];
    for (let n = target; n && n !== win && n !== doc; n = n.parentElement) chain.push(n);
    const path_ = target === win ? [win] : target === doc ? [win, doc] : [win, doc, ...chain.reverse()];
    const run = (node, phase) => {
      for (const l of node.listeners.of(type)) {
        if (e.halted) return;
        if (phase === "capture" && !l.capture) continue;
        if (phase === "bubble" && l.capture) continue;
        l.fn.call(node, e);
      }
    };
    for (const node of path_.slice(0, -1)) { if (e.stopped) return e; run(node, "capture"); }
    if (e.stopped) return e;
    run(path_[path_.length - 1], "target");
    for (const node of path_.slice(0, -1).reverse()) { if (e.stopped) return e; run(node, "bubble"); }
    return e;
  }

  class Node {
    constructor(tag, attrs = {}, children = []) {
      this.tagName = tag.toUpperCase();
      this.attrs = {};
      Object.keys(attrs).forEach((k) => { this.attrs[k] = String(attrs[k]); });
      this.children = [];
      this.parentElement = null;
      this.listeners = listeners();
      this.text = "";
      this.disabled = false;
      this.checked = false;
      this.defaultChecked = false;
      this.value = "";
      this.defaultValue = "";
      this.clicks = 0;
      children.forEach((c) => this.append(c));
    }
    append(child) { child.parentElement = this; this.children.push(child); return child; }
    appendChild(child) { return this.append(child); }
    remove() {
      const p = this.parentElement;
      if (p) p.children = p.children.filter((c) => c !== this);
      this.parentElement = null;
    }
    get id() { return this.attrs.id || ""; }
    get name() { return this.attrs.name; }
    get type() { return this.attrs.type || (this.tagName === "TEXTAREA" ? "textarea" : "text"); }
    get dataset() {
      const out = {};
      Object.keys(this.attrs).filter((k) => k.startsWith("data-")).forEach((k) => {
        out[k.slice(5).replace(/-(\w)/g, (_m, c) => c.toUpperCase())] = this.attrs[k];
      });
      return out;
    }
    get isConnected() { return this === root || (!!this.parentElement && this.parentElement.isConnected); }
    get isContentEditable() { return this.attrs.contenteditable === "true"; }
    get textContent() { return this.text + this.children.map((c) => c.textContent).join(""); }
    get innerHTML() {
      return this.text + this.children.map((c) => "<" + c.tagName + ">" + c.innerHTML + "</>").join("");
    }
    classes() { return (this.attrs.class || "").split(/\s+/).filter(Boolean); }
    getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; }
    setAttribute(k, v) { this.attrs[k] = String(v); }
    removeAttribute(k) { delete this.attrs[k]; }
    hasAttribute(k) { return k in this.attrs; }
    matches(selector) {
      if (selector === ":modal") return !!this.modal;
      if (selector === ":popover-open") return false;
      return selector.split(",").some((one) => matchesOne(this, one));
    }
    closest(selector) {
      for (let n = this; n; n = n.parentElement) if (n.matches(selector)) return n;
      return null;
    }
    contains(other) {
      for (let n = other; n; n = n.parentElement) if (n === this) return true;
      return false;
    }
    querySelectorAll(selector) {
      const found = [];
      const walk = (n) => n.children.forEach((c) => { if (c.matches(selector)) found.push(c); walk(c); });
      walk(this);
      return found;
    }
    querySelector(selector) { return this.querySelectorAll(selector)[0] || null; }
    addEventListener(type, fn, capture) { this.listeners.add(type, fn, capture); }
    removeEventListener(type, fn) { this.listeners.remove(type, fn); }
    focus() { doc.activeElement = this; dispatch(this, "focusin"); }
    click() { this.clicks += 1; return dispatch(this, "click", { isTrusted: false, detail: 0 }); }
    // <dialog>
    get open() { return "open" in this.attrs; }
    showModal() { this.modal = true; this.attrs.open = ""; this.shown = (this.shown || 0) + 1; }
    close() {
      if (!this.open) return;
      this.modal = false;
      delete this.attrs.open;
      dispatch(this, "close");
    }
  }

  const root = new Node("body");
  doc.activeElement = root;
  doc.body = root;
  doc.documentElement = root;
  doc.querySelectorAll = (s) => root.querySelectorAll(s);
  doc.querySelector = (s) => root.querySelector(s);
  doc.getElementById = (id) => root.querySelectorAll("[id]").find((n) => n.id === id) || null;

  const el = (tag, attrs, children) => new Node(tag, attrs, children);
  return { win, doc, root, el, dispatch };
}

// ── The page with the shipped code on it ──────────────────────────────────

function boot() {
  const p = page();
  const { win, doc } = p;
  const clock = { now: 100000 };
  const FakeDate = { now: () => clock.now };
  win.PhoenixKitAdminHooks = {};
  win.dispatched = [];
  win.dispatchEvent = (e) => win.dispatched.push(e);
  win.matchMedia = () => ({ matches: false });
  const CustomEventStub = function (name, o) { this.type = name; this.detail = o && o.detail; };

  // phoenix_kit.js's guard for class-driven modals, which sees the same
  // events (it is on the page before the admin bundle).
  const publicGuard =
    between(core, "  function isDialogOpenInBrowser(", "\n  if (typeof module") +
    between(core, "  const DISCARD_WINDOW_MS", "  if (typeof module === \"object\" && module.exports) {\n    module.exports.backdropClick");
  new Function("window", "document", "Date", publicGuard)(win, doc, FakeDate);

  const guardSource = between(admin, "  // The media viewer's close guard", "  // End of the media viewer's close guard");
  new Function("window", "document", "Date", guardSource)(win, doc, FakeDate);

  const run = (source) =>
    new Function("window", "document", "Date", "Image", "CustomEvent", "navigator", source)(
      win, doc, FakeDate, function () {}, CustomEventStub, {});
  run(hookSource("ViewerKeydown") + hookSource("ViewerSwipe") + hookSource("MediaViewerDialog"));

  return Object.assign(p, { clock, hooks: win.PhoenixKitAdminHooks, guard: win.__pkViewerGuard, run });
}

function field(p, tag, attrs, saved = "") {
  const f = p.el(tag, attrs);
  f.value = saved;
  f.defaultValue = saved;
  return f;
}

// The question `<.close_ask>` renders, closed.
function question(p, viewerId) {
  return p.el("dialog", { id: viewerId + "-close-ask" });
}

// The media browser's viewer with every field the sidebar can hold.
function browserViewer(p, { prev = true, next = true } = {}) {
  const { el } = p;
  const ids = {};
  ids.title = field(p, "input", { type: "text", name: "details[en][title]" }, "Old title");
  ids.tags = field(p, "input", { type: "text", name: "tags" }, "a, b");
  ids.details = el("form", { id: "meta-form", "phx-submit": "save_media_details" }, [ids.title, ids.tags]);
  ids.comment = field(p, "textarea", { name: "comment" });
  ids.gif = field(p, "input", { type: "text", name: "q", "phx-keyup": "giphy_search" });
  ids.asProject = el("input", { type: "checkbox", name: "post_as_project" });
  ids.asProject.value = "on";
  ids.composer = el("form", { "phx-submit": "add_comment", "phx-change": "update_comment_draft" },
    [ids.comment, ids.gif, ids.asProject]);
  ids.editBody = field(p, "textarea", { name: "content" }, "Posted words");
  ids.editForm = el("form", { "phx-submit": "save_edit" }, [ids.editBody]);
  ids.zoom = field(p, "input", { type: "range", name: "zoom" }, "1");

  const control = (name, tag = "button", more = {}) => {
    const c = el(tag, Object.assign({ "data-pk-leaves": name }, more));
    c.went = 0;
    // What LiveView's own bubble-phase window listener would do.
    c.addEventListener("click", () => { c.went += 1; });
    ids[name] = c;
    return c;
  };
  const inside = [control("close"), control("edit"), control("storage", "a"), ids.details, ids.composer, ids.editForm, ids.zoom];
  if (prev) inside.push(control("prev"));
  if (next) inside.push(control("next"));
  ids.box = el("div", { class: "modal-box" }, inside);
  ids.backdrop = control("backdrop", "div", { class: "modal-backdrop" });
  ids.viewer = el("div", {
    id: "mb-viewer-modal", class: "modal modal-open", "phx-hook": "ViewerKeydown",
    "data-close-guard": "ask", "data-viewer-file": "file-1",
  }, [ids.box, ids.backdrop]);
  ids.ask = question(p, "mb-viewer-modal");
  p.root.append(ids.viewer);
  p.root.append(ids.ask);
  return ids;
}

function mountKeydown(p, v) {
  const pushed = [];
  const hook = Object.assign(Object.create(p.hooks.ViewerKeydown), {
    el: v.viewer,
    pushEventTo: (_t, event, payload) => pushed.push([event, payload.key]),
  });
  hook.mounted();
  return { hook, pushed };
}

function type(p, f, value) {
  f.focus();
  f.value = value;
  p.dispatch(f, "input");
}

const answer = (p, v, word) => p.dispatch(v.viewer, "pk:close-ask-" + word, { isTrusted: false });

// The person presses a key with the focus where it is (or on <body>).
function press(p, key, target) {
  return p.dispatch(target || p.doc.activeElement, "keydown", { key });
}

const blur = (p) => { p.doc.activeElement = p.root; };

function setup(opts) {
  const p = boot();
  const v = browserViewer(p, opts);
  const k = mountKeydown(p, v);
  return { p, v, ...k };
}

// ── What counts as unsaved ────────────────────────────────────────────────

test("nothing typed: every way out goes through at once", () => {
  const { v, p, pushed } = setup();
  assert.equal(p.guard.unsaved(v.viewer), false);
  for (const name of ["close", "backdrop", "prev", "next", "edit", "storage"]) {
    v[name].click();
    assert.equal(v[name].went, 1, name);
  }
  press(p, "Escape");
  press(p, "ArrowRight");
  assert.deepEqual(pushed, [["viewer_keydown", "Escape"], ["viewer_keydown", "ArrowRight"]]);
  assert.equal(v.ask.shown, undefined);
});

test("a details field counts while it differs from its saved value", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  assert.equal(p.guard.unsaved(v.viewer), true);
  type(p, v.title, "Old title");
  assert.equal(p.guard.unsaved(v.viewer), false, "typed back to what is saved");
  type(p, v.tags, "a, b, c");
  assert.equal(p.guard.unsaved(v.viewer), true);
});

test("a field the person never touched does not count, whatever it holds", () => {
  const { v, p } = setup();
  v.title.value = "set by a script";
  assert.equal(p.guard.unsaved(v.viewer), false);
  p.dispatch(v.title, "input", { isTrusted: false });
  assert.equal(p.guard.unsaved(v.viewer), false, "a script's event is not the person's");
});

test("a comment counts when it is not blank, even once the server echoed the draft", () => {
  const { v, p } = setup();
  type(p, v.comment, "   ");
  assert.equal(p.guard.unsaved(v.viewer), false);
  type(p, v.comment, "Nice");
  v.comment.defaultValue = "Nice";
  assert.equal(p.guard.unsaved(v.viewer), true);
});

test("a comment being edited counts while it differs from what was posted", () => {
  const { v, p } = setup();
  type(p, v.editBody, "Posted words, changed");
  assert.equal(p.guard.unsaved(v.viewer), true);
  type(p, v.editBody, "Posted words");
  assert.equal(p.guard.unsaved(v.viewer), false);
});

test("search boxes, checkboxes left as they were and fields outside a form do not count", () => {
  const { v, p } = setup();
  type(p, v.gif, "cats");
  type(p, v.zoom, "3");
  p.dispatch(v.asProject, "change");
  assert.equal(p.guard.unsaved(v.viewer), false);
  v.asProject.checked = true;
  assert.equal(p.guard.unsaved(v.viewer), true);
});

test("a field that left the page no longer counts", () => {
  const { v, p } = setup();
  type(p, v.comment, "posted");
  v.composer.remove();
  assert.equal(p.guard.unsaved(v.viewer), false);
});

// The rich comment editor: a contenteditable, a markdown textarea and an
// HTML textarea under one `phx-hook="Leaf"` root, one of them showing.
function leaf(p, v, form, saved) {
  const visual = p.el("div", { "data-editor-visual": "", contenteditable: "true" });
  visual.text = saved;
  const source = field(p, "textarea", {}, saved);
  const wrapVisual = p.el("div", { "data-visual-wrapper": "" }, [visual]);
  const wrapSource = p.el("div", { "data-markdown-wrapper": "", class: "hidden" }, [source]);
  const rootEl = p.el("div", { "phx-hook": "Leaf" }, [wrapVisual, wrapSource]);
  form.append(rootEl);
  return { visual, source, wrapVisual, wrapSource, rootEl };
}

test("rich comment editor: counts when it holds text or a picture", () => {
  const { v, p } = setup();
  const l = leaf(p, v, v.composer, "");
  l.visual.focus();
  l.visual.text = "​  ";
  assert.equal(p.guard.unsaved(v.viewer), false);
  l.visual.text = "Hello";
  assert.equal(p.guard.unsaved(v.viewer), true);
  l.visual.text = "";
  l.visual.append(p.el("img"));
  assert.equal(p.guard.unsaved(v.viewer), true);
});

test("rich comment editor: the surface that is showing is the one judged", () => {
  const { v, p } = setup();
  const l = leaf(p, v, v.composer, "");
  l.visual.focus();
  l.visual.text = "left behind in the hidden surface";
  l.wrapVisual.setAttribute("class", "hidden");
  l.wrapSource.removeAttribute("class");
  l.source.value = "";
  assert.equal(p.guard.unsaved(v.viewer), false);
  l.source.value = "typed as markdown";
  assert.equal(p.guard.unsaved(v.viewer), true);
});

test("rich editor over a posted comment: counts once it differs from what was there", () => {
  const { v, p } = setup();
  const l = leaf(p, v, v.editForm, "Posted words");
  l.visual.focus();
  assert.equal(p.guard.unsaved(v.viewer), false, "only looked at");
  l.visual.text = "Posted words, changed";
  assert.equal(p.guard.unsaved(v.viewer), true);
});

// ── The click paths ───────────────────────────────────────────────────────

for (const name of ["close", "backdrop", "prev", "next", "edit", "storage"]) {
  test(`${name}: asks first; Stay does nothing, Leave does it exactly once`, () => {
    const { v, p } = setup();
    type(p, v.title, "New title");
    blur(p);
    const first = p.dispatch(v[name], "click");
    assert.equal(v[name].went, 0, "stopped before LiveView hears it");
    assert.equal(first.defaultPrevented, true);
    assert.equal(v.ask.modal, true, "the question is up");

    answer(p, v, "stay");
    assert.equal(v.ask.modal, false);
    assert.equal(v[name].went, 0);
    assert.equal(v.title.value, "New title", "everything as it was");

    p.dispatch(v[name], "click");
    answer(p, v, "leave");
    answer(p, v, "leave");
    assert.equal(v[name].went, 1);
    assert.equal(v.ask.modal, false);
    assert.equal(p.guard.unsaved(v.viewer), true, "a leave that never happens is still guarded");
  });
}

test("a control a patch replaced while the question was up is found again", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  p.dispatch(v.next, "click");
  v.next.remove();
  const again = v.box.append(p.el("button", { "data-pk-leaves": "next" }));
  answer(p, v, "leave");
  assert.equal(again.clicks, 1);
});

test("a link opened in a new tab leaves nothing, so it is not asked about", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  p.dispatch(v.storage, "click", { ctrlKey: true });
  assert.equal(v.storage.went, 1);
  assert.equal(v.ask.shown, undefined);
});

test("a control outside a viewer that opted in is left alone", () => {
  const p = boot();
  const close = p.el("button", { "data-pk-leaves": "close" });
  const f = field(p, "textarea", { name: "comment" });
  p.root.append(p.el("div", { class: "modal-open" }, [close, p.el("form", { "phx-submit": "x" }, [f])]));
  let went = 0;
  close.addEventListener("click", () => { went += 1; });
  type(p, f, "text");
  close.click();
  assert.equal(went, 1);
});

// ── Two things the guard must forget ──────────────────────────────────────

test("after Save the viewer closes without a word, the focused field included", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  type(p, v.comment, "still a draft");
  // Enter-to-save: the field keeps the focus, so the patch leaves its default.
  p.dispatch(p.win, "phx:pk:dialog-saved", { detail: { id: "meta-form" } });
  assert.equal(v.title.defaultValue, "New title", "what is saved now");
  assert.equal(p.guard.unsaved(v.viewer), true, "the comment is not saved by that");
  v.composer.remove();
  assert.equal(p.guard.unsaved(v.viewer), false);
  type(p, v.title, "Old title");
  assert.equal(p.guard.unsaved(v.viewer), true, "differs from the NEW saved value");
});

test("the class-modal guard's own latch does not outlive Save", () => {
  const { v, p, pushed } = setup();
  type(p, v.title, "New title");
  p.dispatch(p.win, "phx:pk:dialog-saved", { detail: { id: "meta-form" } });
  blur(p);
  press(p, "Escape");
  assert.deepEqual(pushed, [["viewer_keydown", "Escape"]]);
  p.dispatch(v.backdrop, "click");
  assert.equal(v.backdrop.went, 1);
});

test("a typed-and-reverted field does not leave the class-modal nudge behind", () => {
  const { v, p } = setup();
  type(p, v.title, "x");
  type(p, v.title, "Old title");
  p.dispatch(v.backdrop, "click");
  assert.equal(v.backdrop.went, 1);
});

test("moving to another file forgets what was typed on the last one", () => {
  const { v, p, hook } = setup();
  type(p, v.title, "New title");
  p.dispatch(v.close, "click");
  v.viewer.setAttribute("data-viewer-file", "file-2");
  hook.updated();
  assert.equal(v.ask.modal, false, "the question was about the other file");
  assert.equal(p.guard.unsaved(v.viewer), false);
  answer(p, v, "leave");
  assert.equal(v.close.went, 0, "the stopped action is dropped with it");
  assert.equal(!!v.viewer._pkTouched, false);
});

test("a patch of the same file keeps the question and what it guards", () => {
  const { v, p, hook } = setup();
  type(p, v.title, "New title");
  p.dispatch(v.close, "click");
  hook.updated();
  assert.equal(v.ask.modal, true);
  assert.equal(p.guard.unsaved(v.viewer), true);
});

// ── Keys ──────────────────────────────────────────────────────────────────

for (const key of ["Escape", "ArrowLeft", "ArrowRight"]) {
  test(`${key}: asks first; Stay does nothing, Leave sends the same key once`, () => {
    const { v, p, pushed } = setup();
    type(p, v.title, "New title");
    blur(p);
    const e = press(p, key);
    assert.equal(e.defaultPrevented, true, "or the same Escape would answer the question");
    assert.equal(v.ask.modal, true);
    assert.deepEqual(pushed, []);
    answer(p, v, "stay");
    assert.deepEqual(pushed, []);
    p.clock.now += 1000;
    press(p, key);
    answer(p, v, "leave");
    assert.deepEqual(pushed, [["viewer_keydown", key]]);
  });
}

test("while the question is up the viewer ignores keys", () => {
  const { v, p, pushed } = setup();
  type(p, v.title, "New title");
  blur(p);
  press(p, "Escape");
  for (const key of ["Escape", "ArrowLeft", "ArrowRight"]) {
    const e = press(p, key, v.ask);
    assert.equal(e.defaultPrevented, false, key + " is the question's own");
  }
  assert.deepEqual(pushed, []);
  assert.equal(v.ask.shown, 1);
});

test("the Escape that said Stay does not ask again", () => {
  const { v, p, pushed } = setup();
  type(p, v.title, "New title");
  blur(p);
  press(p, "Escape");
  answer(p, v, "stay");
  press(p, "Escape");
  assert.equal(v.ask.modal, false);
  assert.deepEqual(pushed, []);
});

test("Escape or an arrow in a field closes nothing, so nothing is asked", () => {
  const { v, p, pushed } = setup();
  type(p, v.comment, "draft");
  press(p, "Escape");
  press(p, "ArrowRight");
  assert.equal(v.ask.shown, undefined);
  assert.deepEqual(pushed, []);
});

test("an arrow past the last file steps nowhere, so nothing is asked", () => {
  const { v, p } = setup({ next: false });
  type(p, v.title, "New title");
  blur(p);
  press(p, "ArrowRight");
  assert.equal(v.ask.shown, undefined);
});

test("closing the question by its own button does not answer Stay a second time", () => {
  const { v, p } = setup();
  let stamped = null;
  v.ask.addEventListener("close", () => { stamped = v.ask._pkStackClosePushedAt; });
  type(p, v.title, "New title");
  p.dispatch(v.close, "click");
  answer(p, v, "leave");
  assert.equal(stamped, p.clock.now, "PkDialog reads this stamp and skips its echo");
});

test("a dialog open over the viewer keeps its Escape", () => {
  const { v, p, pushed } = setup();
  type(p, v.title, "New title");
  blur(p);
  const over = p.root.append(p.el("dialog", { id: "removal" }));
  over.showModal();
  press(p, "Escape");
  assert.equal(v.ask.shown, undefined);
  assert.deepEqual(pushed, []);
});

// ── Swipe ─────────────────────────────────────────────────────────────────

function mountSwipe(p, v) {
  const marker = p.el("div", {
    "phx-hook": "ViewerSwipe", "data-has-prev": "true", "data-has-next": "true", "data-target": "#mb",
  });
  const pane = v.box.append(p.el("div", {}, [marker]));
  const pushed = [];
  const hook = Object.assign(Object.create(p.hooks.ViewerSwipe), {
    el: marker,
    pushEventTo: (_t, event, payload) => pushed.push([event, payload.dir]),
  });
  hook.mounted();
  const swipe = (direction) => p.dispatch(pane, "fresco:swipe", { detail: { direction } });
  return { swipe, pushed };
}

test("a swipe asks first; Leave steps the way it went", () => {
  const { v, p } = setup();
  const s = mountSwipe(p, v);
  type(p, v.title, "New title");
  s.swipe("left");
  assert.deepEqual(s.pushed, []);
  answer(p, v, "stay");
  assert.deepEqual(s.pushed, []);
  s.swipe("right");
  answer(p, v, "leave");
  assert.deepEqual(s.pushed, [["step_viewer", "prev"]]);
});

// ── Gallery mode ──────────────────────────────────────────────────────────

function mountGallery(p, v) {
  const steps = [];
  const pushed = [];
  let options;
  const engine = {
    shown: false,
    step(dir) { steps.push(dir); return true; },
    setItems() {}, isShown() { return this.shown; }, isBusy: () => false,
    currentKey: () => "file-1", hide() {}, release: () => false, destroy() {},
  };
  p.win.Fresco = { gallery: (o) => { options = o; return engine; }, viewerFor: () => null };
  p.win.devicePixelRatio = 1;
  const source = between(admin, "  var GALLERY_SETTLE_MS", "  var viewerGalleryHook = {") +
    between(admin, "  var viewerGalleryHook = {", "  window.PhoenixKitAdminHooks.ViewerGallery = lazyHook") +
    "window.__galleryHook = viewerGalleryHook;";
  new Function("window", "document", "adoptStyle", "setTimeout", "clearTimeout", "setInterval", "clearInterval", "requestAnimationFrame", source)(
    p.win, Object.assign(p.doc, { createElement: () => p.el("style"), head: p.root.append(p.el("head")) }),
    () => {}, () => 1, () => {}, () => 1, () => {}, () => {});
  const el = v.viewer.append(p.el("div", { id: "mb-gallery", "data-gallery": "{}", "data-current": "file-1" }));
  const hook = Object.assign(Object.create(p.win.__galleryHook), {
    el, pushEventTo: (_t, event, payload) => pushed.push([event, payload.dir]),
  });
  hook.mounted();
  const pointer = (name, x, y, more) =>
    p.dispatch(v.box, name, Object.assign({ clientX: x, clientY: y, pointerId: 1, button: 0, isPrimary: true }, more));
  return { engine, steps, pushed, options: () => options, pointer, hook };
}

test("gallery: an arrow asks before the strip slides; Leave slides", () => {
  const { v, p, pushed } = setup();
  const g = mountGallery(p, v);
  type(p, v.title, "New title");
  blur(p);
  press(p, "ArrowRight");
  assert.deepEqual(g.steps, []);
  assert.deepEqual(pushed, [], "nor does the plain step run");
  assert.equal(v.ask.modal, true);
  press(p, "ArrowRight", v.ask);
  assert.deepEqual(g.steps, [], "ignored while asking");
  answer(p, v, "leave");
  assert.deepEqual(g.steps, [1]);
});

test("gallery: with nothing typed the strip slides as before", () => {
  const { v, p } = setup();
  const g = mountGallery(p, v);
  press(p, "ArrowLeft");
  assert.deepEqual(g.steps, [-1]);
  assert.equal(g.options().canStart({ type: "pointerdown" }), true);
});

test("gallery: a tab asks before the strip slides; Leave slides", () => {
  const { v, p } = setup();
  v.prev.setAttribute("phx-click", "step_viewer");
  v.prev.setAttribute("phx-value-dir", "prev");
  const g = mountGallery(p, v);
  type(p, v.title, "New title");
  p.dispatch(v.prev, "click");
  assert.deepEqual(g.steps, []);
  answer(p, v, "leave");
  assert.deepEqual(g.steps, [-1]);
});

test("gallery: a sideways drag is refused and asks; a tap asks nothing", () => {
  const { v, p } = setup();
  const g = mountGallery(p, v);
  type(p, v.title, "New title");

  assert.equal(g.options().canStart({ type: "pointerdown", clientX: 200, clientY: 100, pointerId: 1 }), false);
  g.pointer("pointerup", 202, 101);
  assert.equal(v.ask.shown, undefined, "a tap");

  g.options().canStart({ type: "pointerdown", clientX: 200, clientY: 100, pointerId: 1 });
  g.pointer("pointerup", 90, 110);
  assert.equal(v.ask.modal, true);
  answer(p, v, "leave");
  assert.deepEqual(g.steps, [1], "dragged left: the next one");
});

test("gallery: a pinch is not a slide", () => {
  const { v, p } = setup();
  const g = mountGallery(p, v);
  type(p, v.title, "New title");
  g.options().canStart({ type: "pointerdown", clientX: 200, clientY: 100, pointerId: 1 });
  g.pointer("pointerdown", 250, 100, { pointerId: 2 });
  g.pointer("pointerup", 90, 100);
  assert.equal(v.ask.shown, undefined);
});

test("gallery: a sideways trackpad scroll is refused and asks", () => {
  const { v, p } = setup();
  const g = mountGallery(p, v);
  type(p, v.title, "New title");
  assert.equal(g.options().canStart({ type: "wheel", deltaX: -30 }), false);
  assert.equal(v.ask.modal, true);
  answer(p, v, "leave");
  assert.deepEqual(g.steps, [-1]);
});

// ── The lightbox <dialog> ─────────────────────────────────────────────────

function lightbox(p) {
  const comment = field(p, "textarea", { name: "comment" });
  const form = p.el("form", { "phx-submit": "add_comment", "phx-change": "update_comment_draft" }, [comment]);
  const prev = p.el("button", { "data-pk-leaves": "prev" });
  const file = p.el("input", { type: "file", name: "attachment" });
  const ask = question(p, "lb");
  const viewer = p.el("dialog", {
    id: "lb", "phx-hook": "MediaViewerDialog", "data-close-guard": "ask", "data-viewer-file": "u1",
  }, [prev, form, file, ask]);
  p.root.append(viewer);
  const pushed = [];
  const hook = Object.assign(Object.create(p.hooks.MediaViewerDialog), {
    el: viewer,
    pushEventTo: (_t, event, payload) => pushed.push([event, payload.key]),
  });
  hook.mounted();
  const cancel = (target = viewer) => p.dispatch(target, "cancel");
  return { viewer, comment, prev, file, ask, hook, pushed, cancel };
}

test("lightbox, nothing typed: Escape and arrows as before", () => {
  const p = boot();
  const l = lightbox(p);
  const e = press(p, "Escape", l.viewer);
  assert.equal(e.defaultPrevented, false, "the browser makes its close request");
  l.cancel();
  press(p, "ArrowLeft", l.viewer);
  assert.deepEqual(l.pushed, [["viewer_keydown", "Escape"], ["viewer_keydown", "ArrowLeft"]]);
});

test("lightbox: Escape from the comment box asks; Leave closes", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  const e = press(p, "Escape");
  assert.equal(e.defaultPrevented, true, "no close request, so no `cancel`");
  assert.equal(l.ask.modal, true);
  assert.deepEqual(l.pushed, []);
  answer(p, l, "leave");
  assert.deepEqual(l.pushed, [["viewer_keydown", "Escape"]]);
});

test("lightbox: Escape pressed with focus nowhere, and a close request with no key, ask too", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  blur(p);
  press(p, "Escape", p.root);
  assert.equal(l.ask.modal, true);
  answer(p, l, "stay");
  p.clock.now += 1000;
  const e = l.cancel();
  assert.equal(e.defaultPrevented, true);
  assert.equal(l.ask.modal, true);
  assert.deepEqual(l.pushed, []);
});

test("lightbox: the question's own Escape neither closes the lightbox nor asks again", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  press(p, "Escape");
  const key = press(p, "Escape", l.ask);
  assert.equal(key.defaultPrevented, false, "the question takes it as its close request");
  const e = l.cancel(l.ask);
  assert.equal(e.defaultPrevented, false);
  answer(p, l, "stay");
  assert.equal(l.ask.modal, false);
  assert.deepEqual(l.pushed, []);
  // Chromium may hand the same Escape to the lightbox as well.
  l.cancel();
  assert.equal(l.ask.modal, false);
  assert.deepEqual(l.pushed, []);
});

test("lightbox: a dismissed file picker is not a request to close", () => {
  const p = boot();
  const l = lightbox(p);
  l.cancel(l.file);
  assert.deepEqual(l.pushed, []);
});

test("lightbox: a field's own Escape binding keeps the key", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  l.comment.setAttribute("phx-keydown", "cancel_decoration_edit");
  l.comment.setAttribute("phx-key", "escape");
  const e = press(p, "Escape");
  assert.equal(e.defaultPrevented, true);
  assert.equal(l.ask.shown, undefined);
});

test("lightbox: an arrow and a tab ask; Leave steps", () => {
  const p = boot();
  const l = lightbox(p);
  let went = 0;
  l.prev.addEventListener("click", () => { went += 1; });
  type(p, l.comment, "draft");
  press(p, "ArrowLeft");
  assert.equal(l.ask.shown, undefined, "the arrow moved the caret");
  blur(p);
  press(p, "ArrowLeft", l.viewer);
  assert.deepEqual(l.pushed, []);
  answer(p, l, "leave");
  assert.deepEqual(l.pushed, [["viewer_keydown", "ArrowLeft"]]);
  p.dispatch(l.prev, "click");
  assert.equal(went, 0);
  answer(p, l, "leave");
  assert.equal(went, 1);
});

// The browser lets a close request be refused only once per user activation.
// One it will not let go of closes the dialog whatever is done here, and a
// question opened inside a closed dialog would block the page unseen.
test("lightbox: a close request that cannot be refused closes, with no question", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  p.dispatch(l.viewer, "cancel", { cancelable: false });
  assert.equal(l.ask.shown, undefined);
  assert.deepEqual(l.pushed, [["viewer_keydown", "Escape"]], "or the server would never hear of it");
});

test("lightbox: Escape with focus nowhere leaves a dialog over it alone", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  blur(p);
  p.root.append(p.el("dialog", { id: "over" })).showModal();
  const e = press(p, "Escape", p.root);
  assert.equal(e.defaultPrevented, false);
  assert.equal(l.ask.shown, undefined);
});

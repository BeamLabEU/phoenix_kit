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
  const topLayer = [];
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
    showModal() {
      this.modal = true;
      this.attrs.open = "";
      this.shown = (this.shown || 0) + 1;
      topLayer.push(this);
    }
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
  // All outside the last modal opened is inert, so every point hits it.
  doc.elementFromPoint = () => topLayer.filter((d) => d.modal && d.isConnected).pop() || root;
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
  const observers = [];
  win.MutationObserver = class {
    constructor(callback) { this.callback = callback; }
    observe(target) { this.target = target; observers.push(this); }
    disconnect() { observers.splice(observers.indexOf(this), 1); }
  };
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

  return Object.assign(p, { clock, observers, FakeDate, hooks: win.PhoenixKitAdminHooks, guard: win.__pkViewerGuard, run });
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
  ids.metaForm = el("form", { id: "meta-form", "phx-submit": "save_media_details" }, [ids.title, ids.tags]);
  ids.comment = field(p, "textarea", { name: "comment" });
  ids.gif = field(p, "input", { type: "text", name: "q", "phx-keyup": "giphy_search" });
  ids.asProject = el("input", { type: "checkbox", name: "post_as_project" });
  ids.asProject.value = "on";
  ids.composer = el("form", { id: "composer", "phx-submit": "add_comment", "phx-change": "update_comment_draft" },
    [ids.comment, ids.gif, ids.asProject]);
  ids.editBody = field(p, "textarea", { name: "content" }, "Posted words");
  ids.editForm = el("form", { id: "edit-form", "phx-submit": "save_edit" }, [ids.editBody]);
  ids.zoom = field(p, "input", { type: "range", name: "zoom" }, "1");

  const control = (name, tag = "button", more = {}) => {
    const c = el(tag, Object.assign({ "data-pk-leaves": name }, more));
    c.went = 0;
    // What LiveView's own bubble-phase window listener would do.
    c.addEventListener("click", () => { c.went += 1; });
    ids[name] = c;
    return c;
  };
  ids.commentsBox = el("div", { id: "comments-box" }, [ids.composer, ids.editForm]);
  ids.sidebarBox = el("div", { "data-viewer-sidebar": "" }, [ids.metaForm, ids.commentsBox]);
  // The annotation reply popover floats over the picture, outside the sidebar.
  ids.reply = field(p, "textarea", { name: "comment" });
  ids.popover = el("form", { "phx-submit": "post", "phx-change": "update_draft" }, [ids.reply]);
  // The two controls that take fields off the page without leaving the viewer.
  const sidebar = control("sidebar", "button", { "data-pk-drops": "[data-viewer-sidebar]" });
  const detailsToggle = control("details", "button", { "data-pk-drops": "form[phx-submit=save_media_details]" });
  const inside = [control("close"), control("edit"), control("storage", "a"), sidebar, detailsToggle,
    ids.sidebarBox, ids.popover, ids.zoom];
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

// What the browser does on Save / Post, and what the server says once it did.
const submit = (p, form) => p.dispatch(form, "submit");
const savedSignal = (p, id) => p.dispatch(p.win, "phx:pk:dialog-saved", { detail: { id } });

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

test("search boxes, a composer's options and fields outside a form do not count", () => {
  const { v, p } = setup();
  type(p, v.gif, "cats");
  type(p, v.zoom, "3");
  // "Post as project": posting does not reset it, so it must not keep asking.
  v.asProject.checked = true;
  p.dispatch(v.asProject, "change");
  assert.equal(p.guard.unsaved(v.viewer), false);
});

test("a posted comment no longer counts: the box is re-keyed, not rewritten", () => {
  const { v, p } = setup();
  type(p, v.comment, "Nice");
  assert.equal(p.guard.unsaved(v.viewer), true);
  // What the comments component does on a successful post: a new textarea
  // (`draft_seq` in its id), since the patch would not clear a focused one.
  v.comment.remove();
  v.composer.append(field(p, "textarea", { name: "comment" }));
  assert.equal(p.guard.unsaved(v.viewer), false);
});

test("a posted annotation reply no longer counts: its popover is gone", () => {
  const { v, p } = setup();
  type(p, v.reply, "Agreed");
  assert.equal(p.guard.unsaved(v.viewer), true);
  v.popover.remove();
  assert.equal(p.guard.unsaved(v.viewer), false);
});

test("a field that left the page no longer counts", () => {
  const { v, p } = setup();
  type(p, v.comment, "posted");
  v.composer.remove();
  assert.equal(p.guard.unsaved(v.viewer), false);
});

// The rich comment editor: a contenteditable, a markdown textarea and an
// HTML textarea under one `phx-hook="Leaf"` root, one of them showing. Leaf
// keeps its markdown in a hidden field of the form, written at mount and on
// every change.
function leaf(p, v, form, saved) {
  const visual = p.el("div", { "data-editor-visual": "", contenteditable: "true" });
  visual.text = saved;
  const source = field(p, "textarea", {}, saved);
  const wrapVisual = p.el("div", { "data-visual-wrapper": "" }, [visual]);
  const wrapSource = p.el("div", { "data-markdown-wrapper": "", class: "hidden" }, [source]);
  const rootEl = p.el("div", { "phx-hook": "Leaf", "data-initial-markdown": saved }, [wrapVisual, wrapSource]);
  form.append(rootEl);
  const l = { visual, source, wrapVisual, wrapSource, rootEl, form, sync: null };
  // Leaf's `_syncFormInput`: the field is made if a patch took it, then set.
  l.push = (markdown) => {
    if (!l.sync || !l.sync.isConnected) {
      l.sync = form.append(p.el("input", { type: "hidden", name: "content", "data-leaf-sync-input": "e1" }));
    }
    l.sync.value = markdown;
    p.observers.filter((o) => o.target.contains(l.sync))
      .forEach((o) => o.callback([{ type: "attributes", target: l.sync, addedNodes: [] }]));
  };
  l.push(saved);
  return l;
}

// What the person does with it.
const rich = {
  // Putting the caret in rewrites the block into its source form: new HTML,
  // the same markdown, no event and no push.
  look(p, l) { l.visual.focus(); l.visual.text = "SOURCE " + l.visual.text; l.visual.append(p.el("span")); },
  // Focus leaving the editor: Leaf flushes, changed or not.
  leave(p, l, markdown) { blur(p); l.push(markdown); },
};
const edits = {
  typing(p, l, next) { l.visual.text = next; p.dispatch(l.visual, "input"); l.push(next); },
  "a paste"(p, l, next) {
    p.dispatch(l.visual, "paste");
    l.visual.text = next;
    p.dispatch(l.visual, "input");
    l.push(next);
  },
  // Most toolbar actions and shortcuts: the document changes and Leaf pushes,
  // with no event at all.
  "a toolbar format"(p, l, next) { l.visual.focus(); l.visual.text = next; l.push(next); },
  // Others announce themselves with an event of Leaf's own making.
  "Leaf's own input event"(p, l, next) {
    l.visual.text = next;
    p.dispatch(l.visual, "input", { isTrusted: false });
    l.push(next);
  },
};

const posted = {
  plain: "Posted words",
  link: "See [the docs](https://example.test/a)",
};

// Both viewers, each with a posted comment open for editing.
const editing = {
  "media browser"(markdown) {
    const { p, v, pushed } = setup();
    const l = leaf(p, v, v.editForm, markdown);
    return {
      p, l, ask: v.ask, viewer: v.viewer,
      close() { p.dispatch(v.close, "click"); return v.close.went === 1; },
      escape() { const n = pushed.length; press(p, "Escape", p.root); return pushed.length > n; },
    };
  },
  lightbox(markdown) {
    const p = boot();
    const box = lightbox(p);
    const l = leaf(p, null, box.editForm, markdown);
    return {
      p, l, ask: box.ask, viewer: box.viewer,
      close() { p.dispatch(box.closeButton, "click"); return box.closeButton.went === 1; },
      // Not prevented: the browser's close request follows.
      escape() { return !press(p, "Escape", p.doc.activeElement).defaultPrevented; },
    };
  },
};

for (const [viewer, open] of Object.entries(editing)) {
  for (const [kind, markdown] of Object.entries(posted)) {
    test(`${viewer}, ${kind} comment: looking into it, then ✕, asks nothing`, () => {
      const c = open(markdown);
      rich.look(c.p, c.l);
      rich.leave(c.p, c.l, markdown);
      assert.equal(c.close(), true);
      assert.equal(c.ask.shown, undefined);
    });

    test(`${viewer}, ${kind} comment: looking into it, then Escape, asks nothing`, () => {
      const c = open(markdown);
      rich.look(c.p, c.l);
      if (viewer === "lightbox") assert.equal(c.escape(), true, "from inside the editor");
      rich.leave(c.p, c.l, markdown);
      assert.equal(c.escape(), true);
      assert.equal(c.ask.shown, undefined);
    });

    for (const [what, edit] of Object.entries(edits)) {
      test(`${viewer}, ${kind} comment: ${what} asks`, () => {
        const c = open(markdown);
        rich.look(c.p, c.l);
        edit(c.p, c.l, "**" + markdown + "**");
        rich.leave(c.p, c.l, "**" + markdown + "**");
        assert.equal(c.close(), false);
        assert.equal(c.ask.modal, true);
      });
    }
  }
}

test("rich editor: Leaf rewriting an untouched comment's markdown on blur is not an edit", () => {
  const c = editing["media browser"]("one\ntwo");
  rich.look(c.p, c.l);
  rich.leave(c.p, c.l, "one two");
  assert.equal(c.close(), true);
});

test("rich editor: an edit taken back reads as saved", () => {
  const c = editing["media browser"](posted.plain);
  rich.look(c.p, c.l);
  edits.typing(c.p, c.l, "Posted words!");
  edits.typing(c.p, c.l, posted.plain);
  assert.equal(c.p.guard.unsaved(c.viewer), false);
});

// A patch of the comment takes Leaf's field away (the server never rendered
// it), usually well before the person leaves.
test("rich editor: an edit still asks once a patch has taken Leaf's field", () => {
  const c = editing["media browser"](posted.plain);
  rich.look(c.p, c.l);
  edits.typing(c.p, c.l, "Changed");
  c.l.sync.remove();
  assert.equal(c.p.guard.unsaved(c.viewer), true);
});

test("rich editor: an edit taken back reads as saved after the patch too", () => {
  const c = editing["media browser"](posted.plain);
  rich.look(c.p, c.l);
  edits.typing(c.p, c.l, "Changed");
  edits.typing(c.p, c.l, posted.plain);
  c.l.sync.remove();
  assert.equal(c.p.guard.unsaved(c.viewer), false);
});

test("rich editor: what the blur flush wrote is remembered as well", () => {
  const c = editing["media browser"](posted.plain);
  rich.look(c.p, c.l);
  edits.typing(c.p, c.l, "Changed");
  // Taken back without a push of its own; Leaf writes it as the focus leaves.
  c.l.visual.text = posted.plain;
  rich.leave(c.p, c.l, posted.plain);
  c.l.sync.remove();
  assert.equal(c.p.guard.unsaved(c.viewer), false);
});

test("rich editor with no markdown field: Leaf's own input event still counts", () => {
  const c = editing["media browser"](posted.plain);
  c.l.sync.remove();
  rich.look(c.p, c.l);
  c.p.dispatch(c.l.visual, "input", { isTrusted: false });
  assert.equal(c.p.guard.unsaved(c.viewer), true);
});

test("rich editor: switching the editor mode without editing asks nothing", () => {
  const c = editing["media browser"](posted.plain);
  rich.look(c.p, c.l);
  c.l.wrapVisual.setAttribute("class", "hidden");
  c.l.wrapSource.removeAttribute("class");
  assert.equal(c.p.guard.unsaved(c.viewer), false);
});

test("rich editor: a saved edit is forgotten", () => {
  const c = editing["media browser"](posted.plain);
  rich.look(c.p, c.l);
  edits["a toolbar format"](c.p, c.l, "**Posted words**");
  submit(c.p, c.l.form);
  savedSignal(c.p, "edit-form");
  assert.equal(c.p.guard.unsaved(c.viewer), false);
});

// The toolbar sends no event: only the markdown field it writes says that
// something changed after the Save.
test("rich editor: a toolbar edit made after Save is newer than what was saved", () => {
  const c = editing["media browser"](posted.plain);
  rich.look(c.p, c.l);
  edits["a toolbar format"](c.p, c.l, "**Posted words**");
  submit(c.p, c.l.form);
  edits["a toolbar format"](c.p, c.l, "*Posted words*");
  savedSignal(c.p, "edit-form");
  assert.equal(c.p.guard.unsaved(c.viewer), true);
});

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
  submit(p, v.metaForm);
  savedSignal(p, "meta-form");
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
  submit(p, v.metaForm);
  savedSignal(p, "meta-form");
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

// ── A saved signal clears only what was saved ─────────────────────────────

test("a saved comment edit leaves an unsaved title asking", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  type(p, v.editBody, "Posted words, changed");
  submit(p, v.editForm);
  savedSignal(p, "edit-form");
  assert.equal(v.editBody.defaultValue, "Posted words, changed", "the signal was heard");
  assert.equal(p.guard.unsaved(v.viewer), true);
  assert.equal(v.title.defaultValue, "Old title", "not rebaselined");
});

test("a saved title leaves a reply draft in the popover asking", () => {
  const { v, p } = setup();
  type(p, v.reply, "Agreed");
  type(p, v.title, "New title");
  submit(p, v.metaForm);
  savedSignal(p, "meta-form");
  assert.equal(p.guard.unsaved(v.viewer), true);
});

test("a signal for a form the person did not submit clears nothing", () => {
  const { v, p } = setup();
  type(p, v.title, "my draft");
  savedSignal(p, "meta-form");
  assert.equal(p.guard.unsaved(v.viewer), true);
});

// A box around several forms cannot say which of them went through.
test("a signal naming a box: a failed post, then a saved edit, still asks", () => {
  const { v, p } = setup();
  type(p, v.comment, "my draft");
  submit(p, v.composer);
  // The post failed, so the draft stays. Then another comment's edit saves.
  type(p, v.editBody, "Posted words, changed");
  submit(p, v.editForm);
  v.editForm.remove();
  savedSignal(p, "comments-box");
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 0);
  assert.equal(v.ask.modal, true);
});

test("a signal naming a box: a refused edit, then a posted comment, still asks", () => {
  const { v, p } = setup();
  type(p, v.editBody, "Posted words, changed");
  submit(p, v.editForm);
  type(p, v.comment, "Nice");
  submit(p, v.composer);
  v.comment.remove();
  v.composer.append(field(p, "textarea", { name: "comment" }));
  savedSignal(p, "comments-box");
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 0);
  assert.equal(v.ask.modal, true);
});

test("typing after the submit is newer than what the signal saved", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  submit(p, v.metaForm);
  type(p, v.title, "Newer still");
  savedSignal(p, "meta-form");
  assert.equal(p.guard.unsaved(v.viewer), true);
});

test("one submit answers one signal", () => {
  const { v, p } = setup();
  type(p, v.title, "first");
  submit(p, v.metaForm);
  savedSignal(p, "meta-form");
  // Text that arrives with no keystroke (a toolbar's insert).
  v.title.value = "second";
  p.dispatch(v.title, "change");
  savedSignal(p, "meta-form");
  assert.equal(p.guard.unsaved(v.viewer), true);
});

// ── Hiding what holds the typed text ──────────────────────────────────────

for (const [name, typed] of [["sidebar", "comment"], ["sidebar", "title"], ["details", "title"]]) {
  test(`hiding (${name}) with unsaved ${typed}: asks; Leave hides exactly once`, () => {
    const { v, p } = setup();
    type(p, v[typed], "New words");
    const toggle = v.viewer.querySelector('[data-pk-leaves="' + name + '"]');
    let went = 0;
    toggle.addEventListener("click", () => { went += 1; });
    p.dispatch(toggle, "click");
    assert.equal(went, 0);
    assert.equal(v.ask.modal, true);
    answer(p, v, "stay");
    p.dispatch(toggle, "click");
    answer(p, v, "leave");
    assert.equal(went, 1);
  });
}

test("hiding asks only for what it would take off the page", () => {
  const { v, p } = setup();
  const toggle = (name) => v.viewer.querySelector('[data-pk-leaves="' + name + '"]');
  type(p, v.reply, "floats over the picture");
  p.dispatch(toggle("sidebar"), "click");
  assert.equal(v.ask.shown, undefined, "the popover stays when the sidebar goes");
  type(p, v.comment, "in the sidebar");
  p.dispatch(toggle("details"), "click");
  assert.equal(v.ask.shown, undefined, "the comment stays when title & description fold");
});

test("showing the sidebar again takes nothing away", () => {
  const { v, p } = setup();
  type(p, v.reply, "draft");
  v.sidebarBox.remove();
  v.viewer.querySelector('[data-pk-leaves="sidebar"]').click();
  assert.equal(v.ask.shown, undefined);
});

// ── No question to show ───────────────────────────────────────────────────

test("without the question one attempt is refused and a second goes through", () => {
  const { v, p } = setup();
  v.ask.remove();
  type(p, v.title, "New title");
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 0);
  p.clock.now += 1000;
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 1);
  p.clock.now += 1000;
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 1, "the next attempt is refused afresh");
  p.clock.now += 5000;
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 1, "a late second try is a first one");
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
  const canvas = v.box.append(p.el("div", { id: "mb-canvas", "phx-hook": "FrescoCanvas" }));
  canvas.getBoundingClientRect = () => ({ width: 800 });
  new Function("window", "document", "adoptStyle", "setTimeout", "clearTimeout", "setInterval", "clearInterval", "requestAnimationFrame", "Date", source)(
    p.win, Object.assign(p.doc, { createElement: () => p.el("style"), head: p.root.append(p.el("head")) }),
    () => {}, () => 1, () => {}, () => 1, () => {}, () => {}, p.FakeDate);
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

// One trackpad event, as Fresco hands it to `canStart`.
function scroll(g, deltaX, more) {
  const e = Object.assign({
    type: "wheel", deltaX, deltaMode: 0, cancelable: true, defaultPrevented: false,
    preventDefault() { this.defaultPrevented = true; },
  }, more);
  assert.equal(g.options().canStart(e), false, "the strip stays put");
  return e;
}

test("gallery: a small sideways scroll asks nothing, and is still consumed", () => {
  const { v, p } = setup();
  const g = mountGallery(p, v);
  type(p, v.title, "New title");
  const e = scroll(g, -3);
  assert.equal(v.ask.shown, undefined);
  assert.equal(e.defaultPrevented, true, "left alone it can become the browser's back gesture");
});

test("gallery: a scroll as far as a slide asks; Leave slides that way", () => {
  const { v, p } = setup();
  const g = mountGallery(p, v);
  type(p, v.title, "New title");
  for (let i = 0; i < 6; i++) scroll(g, -30);
  assert.equal(v.ask.shown, undefined, "180px of a quarter of 800");
  assert.equal(scroll(g, -30).defaultPrevented, true);
  assert.equal(v.ask.modal, true);
  answer(p, v, "leave");
  assert.deepEqual(g.steps, [-1]);
});

test("gallery: scrolls a pause apart do not add up", () => {
  const { v, p } = setup();
  const g = mountGallery(p, v);
  type(p, v.title, "New title");
  scroll(g, 150);
  p.clock.now += 500;
  scroll(g, 150);
  assert.equal(v.ask.shown, undefined);
});

test("gallery: a scroll counted in lines is measured in pixels", () => {
  const { v, p } = setup();
  const g = mountGallery(p, v);
  type(p, v.title, "New title");
  scroll(g, 13, { deltaMode: 1 });
  assert.equal(v.ask.modal, true);
});

// ── The lightbox <dialog> ─────────────────────────────────────────────────

function lightbox(p) {
  const comment = field(p, "textarea", { name: "comment" });
  const form = p.el("form", { "phx-submit": "add_comment", "phx-change": "update_comment_draft" }, [comment]);
  const prev = p.el("button", { "data-pk-leaves": "prev" });
  const file = p.el("input", { type: "file", name: "attachment" });
  const editForm = p.el("form", { "phx-submit": "save_edit" });
  const closeButton = p.el("button", { "data-pk-leaves": "close" });
  closeButton.went = 0;
  closeButton.addEventListener("click", () => { closeButton.went += 1; });
  const ask = question(p, "lb");
  const viewer = p.el("dialog", {
    id: "lb", "phx-hook": "MediaViewerDialog", "data-close-guard": "ask", "data-viewer-file": "u1",
  }, [prev, closeButton, form, editForm, file, ask]);
  p.root.append(viewer);
  const pushed = [];
  const hook = Object.assign(Object.create(p.hooks.MediaViewerDialog), {
    el: viewer,
    pushEventTo: (_t, event, payload) => pushed.push([event, payload.key]),
  });
  hook.mounted();
  const cancel = (target = viewer) => p.dispatch(target, "cancel");
  return { viewer, comment, form, editForm, closeButton, prev, file, ask, hook, pushed, cancel };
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

test("lightbox: its own cancel stamps the close, so a host dialog hearing the same grouped cancel does not push it again", () => {
  const p = boot();
  const l = lightbox(p);
  l.cancel();
  assert.deepEqual(l.pushed, [["viewer_keydown", "Escape"]]);
  assert.ok(l.viewer._pkStackClosePushedAt, "stamped for the host PkDialog");
});

test("lightbox: a cancel that brings the question up closes nothing and stamps nothing", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  blur(p);
  l.cancel();
  assert.equal(l.ask.modal, true);
  assert.deepEqual(l.pushed, []);
  assert.ok(!l.viewer._pkStackClosePushedAt, "a host dialog must still be able to relay the close");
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

test("lightbox: without the question a second Escape still closes", () => {
  const p = boot();
  const l = lightbox(p);
  l.ask.remove();
  type(p, l.comment, "draft");
  blur(p);
  press(p, "Escape", p.root);
  assert.deepEqual(l.pushed, []);
  p.clock.now += 1000;
  press(p, "Escape", p.root);
  assert.deepEqual(l.pushed, [["viewer_keydown", "Escape"]]);
});

// phoenix_kit.js hears the same signal. It acts on the element named and no
// other, so a save in a viewer cannot disarm a host modal around it.
test("a saved signal naming a box inside a host dialog leaves the host's latch alone", () => {
  const p = boot();
  const box = p.el("div", { id: "comments-box" });
  const host = p.root.append(p.el("dialog", { id: "host", "phx-hook": "PkDialog" }, [box]));
  host._pkTouched = true;
  savedSignal(p, "comments-box");
  assert.equal(host._pkTouched, true);
  savedSignal(p, "host");
  assert.equal(host._pkTouched, false, "the public listener is the one running here");
});

// ── Staged media in a composer ────────────────────────────────────────────

const staged = {
  "an attachment": (p) => p.el("input", { type: "file", "data-phx-active-refs": "0" }),
  "a GIF": (p) => p.el("button", { type: "button", "phx-click": "remove_giphy" }),
  "a recording under way": (p) => p.el("div", { "data-recorder-state": "recording" }),
  "a recording being prepared": (p) => p.el("div", { "data-recorder-state": "preparing" }),
};

for (const [what, make] of Object.entries(staged)) {
  test(`${what} staged in a composer asks, with nothing typed`, () => {
    const { v, p } = setup();
    v.composer.append(make(p));
    p.dispatch(v.close, "click");
    assert.equal(v.close.went, 0);
    assert.equal(v.ask.modal, true);
  });
}

test("an empty upload input and an idle recorder are nothing staged", () => {
  const { v, p } = setup();
  v.composer.append(p.el("input", { type: "file", "data-phx-active-refs": "" }));
  v.composer.append(p.el("div", { "data-recorder-state": "idle" }));
  v.composer.append(p.el("div", { "data-recorder-state": "recording", hidden: "" }));
  assert.equal(p.guard.unsaved(v.viewer), false);
});

test("staged media is lost with the sidebar, not with the details fold", () => {
  const { v, p } = setup();
  v.composer.append(staged["an attachment"](p));
  const toggle = (name) => v.viewer.querySelector('[data-pk-leaves="' + name + '"]');
  p.dispatch(toggle("details"), "click");
  assert.equal(v.ask.shown, undefined);
  p.dispatch(toggle("sidebar"), "click");
  assert.equal(v.ask.modal, true);
});

// ── An open menu takes its own Escape ─────────────────────────────────────

const menu = (p, into) =>
  into.append(p.el("ul", { "phx-window-keydown": "close_attach_menu", "phx-key": "escape" }));
// LiveView's window key binding, which is what closes such a menu.
const windowBinding = (p) => {
  const heard = [];
  p.win.addEventListener("keydown", (e) => heard.push(e.key));
  return heard;
};

test("Escape with a menu open closes the menu only: no question, viewer kept", () => {
  const { v, p, pushed } = setup();
  const heard = windowBinding(p);
  type(p, v.comment, "draft");
  blur(p);
  menu(p, v.composer);
  press(p, "Escape", p.root);
  assert.equal(v.ask.shown, undefined);
  assert.deepEqual(pushed, []);
  assert.deepEqual(heard, ["Escape"]);
});

test("lightbox: Escape with a menu open reaches the menu and asks for no close", () => {
  const p = boot();
  const l = lightbox(p);
  const heard = windowBinding(p);
  type(p, l.comment, "draft");
  menu(p, l.form);
  const e = press(p, "Escape");
  assert.equal(e.defaultPrevented, true, "or the dialog's own close request follows");
  assert.equal(l.ask.shown, undefined);
  assert.deepEqual(l.pushed, []);
  assert.deepEqual(heard, ["Escape"]);
});

test("a menu that is not showing does not take the Escape", () => {
  const { v, p } = setup();
  type(p, v.comment, "draft");
  blur(p);
  menu(p, v.composer).getClientRects = () => [];
  press(p, "Escape", p.root);
  assert.equal(v.ask.modal, true);
});

test("with nothing typed, a menu changes nothing about Escape", () => {
  const { v, p, pushed } = setup();
  menu(p, v.composer);
  press(p, "Escape", p.root);
  assert.deepEqual(pushed, [["viewer_keydown", "Escape"]]);
});

// ── A stopped Escape goes no further ──────────────────────────────────────

test("an Escape the guard stops reaches no window binding", () => {
  const { v, p } = setup();
  const heard = windowBinding(p);
  type(p, v.title, "New title");
  blur(p);
  press(p, "Escape", p.root);
  assert.equal(v.ask.modal, true);
  assert.deepEqual(heard, []);
});

test("lightbox: the same", () => {
  const p = boot();
  const l = lightbox(p);
  const heard = windowBinding(p);
  type(p, l.comment, "draft");
  press(p, "Escape");
  assert.equal(l.ask.modal, true);
  assert.deepEqual(heard, []);
});

test("an Escape the guard lets through is heard as before", () => {
  const { p } = setup();
  const heard = windowBinding(p);
  press(p, "Escape", p.root);
  assert.deepEqual(heard, ["Escape"]);
});

// ── Arrows under another dialog ───────────────────────────────────────────

for (const typed of [true, false]) {
  const how = typed ? "with unsaved text" : "with nothing typed";

  test(`arrows under another dialog neither ask nor step, ${how}`, () => {
    const { v, p, pushed } = setup();
    if (typed) type(p, v.title, "New title");
    blur(p);
    p.root.append(p.el("dialog", { id: "over" })).showModal();
    press(p, "ArrowRight", p.root);
    assert.equal(v.ask.shown, undefined);
    assert.deepEqual(pushed, []);
  });

  test(`lightbox: arrows from a dialog over it neither ask nor step, ${how}`, () => {
    const p = boot();
    const l = lightbox(p);
    if (typed) type(p, l.comment, "draft");
    blur(p);
    const over = l.viewer.append(p.el("dialog", { id: "over" }));
    over.showModal();
    press(p, "ArrowLeft", over);
    assert.equal(l.ask.shown, undefined);
    assert.deepEqual(l.pushed, []);
  });

  test(`gallery: arrows under another dialog neither ask nor slide, ${how}`, () => {
    const { v, p, pushed } = setup();
    const g = mountGallery(p, v);
    if (typed) type(p, v.title, "New title");
    blur(p);
    p.root.append(p.el("dialog", { id: "over" })).showModal();
    press(p, "ArrowRight", p.root);
    assert.equal(v.ask.shown, undefined);
    assert.deepEqual(g.steps, []);
    assert.deepEqual(pushed, []);
  });
}

// A dialog opened before the lightbox, not holding it, is underneath: the
// key comes from inside the lightbox, so it is the lightbox's.
test("lightbox over an earlier dialog: with nothing typed an arrow steps", () => {
  const p = boot();
  p.root.append(p.el("dialog", { id: "under" })).showModal();
  const l = lightbox(p);
  press(p, "ArrowRight", l.viewer);
  press(p, "ArrowLeft", l.closeButton);
  assert.deepEqual(l.pushed, [["viewer_keydown", "ArrowRight"], ["viewer_keydown", "ArrowLeft"]]);
});

test("lightbox over an earlier dialog: with unsaved text an arrow asks; Leave steps", () => {
  const p = boot();
  p.root.append(p.el("dialog", { id: "under" })).showModal();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  blur(p);
  press(p, "ArrowLeft", l.viewer);
  assert.equal(l.ask.modal, true);
  assert.deepEqual(l.pushed, []);
  answer(p, l, "leave");
  assert.deepEqual(l.pushed, [["viewer_keydown", "ArrowLeft"]]);
});

// The viewer inside a host <dialog> that is itself stacked over another one,
// which holds neither: that one is underneath.
function stacked(p, v) {
  p.root.append(p.el("dialog", { id: "under" })).showModal();
  const host = p.root.append(p.el("dialog", { id: "host" }));
  for (const node of [v.viewer, v.ask]) {
    node.remove();
    host.append(node);
  }
  host.showModal();
}

test("in stacked dialogs: with nothing typed an arrow from the viewer steps", () => {
  const { v, p, pushed } = setup();
  stacked(p, v);
  press(p, "ArrowRight", v.close);
  assert.deepEqual(pushed, [["viewer_keydown", "ArrowRight"]]);
});

test("in stacked dialogs: with unsaved text an arrow from the viewer asks; Leave steps", () => {
  const { v, p, pushed } = setup();
  stacked(p, v);
  type(p, v.title, "New title");
  blur(p);
  press(p, "ArrowRight", v.close);
  assert.equal(v.ask.modal, true);
  assert.deepEqual(pushed, []);
  answer(p, v, "leave");
  assert.deepEqual(pushed, [["viewer_keydown", "ArrowRight"]]);
});

test("gallery in stacked dialogs: an arrow from the viewer slides, or asks first", () => {
  const { v, p } = setup();
  stacked(p, v);
  const g = mountGallery(p, v);
  press(p, "ArrowRight", v.close);
  assert.deepEqual(g.steps, [1]);
  type(p, v.title, "New title");
  blur(p);
  press(p, "ArrowLeft", v.close);
  assert.equal(v.ask.modal, true);
  assert.deepEqual(g.steps, [1]);
  answer(p, v, "leave");
  assert.deepEqual(g.steps, [1, -1]);
});

test("an arrow from a dialog opened inside the viewer is that dialog's, in a host dialog too", () => {
  const { v, p, pushed } = setup();
  stacked(p, v);
  const inner = v.box.append(p.el("dialog", { id: "inner" }));
  inner.showModal();
  press(p, "ArrowRight", inner);
  assert.deepEqual(pushed, []);
});

// The picker renders the same viewer as a popover.
function stackedViewer({ picker = false } = {}) {
  const p = boot();
  const v = browserViewer(p);
  if (picker) v.viewer.setAttribute("popover", "manual");
  stacked(p, v);
  return { p, v, ...mountKeydown(p, v) };
}

for (const picker of [false, true]) {
  const which = picker ? "picker viewer" : "viewer";

  test(`${which} in stacked dialogs: Escape with unsaved text asks; Leave closes`, () => {
    const { v, p, pushed } = stackedViewer({ picker });
    type(p, v.title, "New title");
    blur(p);
    const e = press(p, "Escape", v.close);
    assert.equal(v.ask.modal, true);
    assert.equal(e.defaultPrevented, true, "or the host dialog takes it as its close request");
    assert.deepEqual(pushed, []);
    answer(p, v, "leave");
    assert.deepEqual(pushed, [["viewer_keydown", "Escape"]]);
  });

  test(`${which} in stacked dialogs: Escape from a dialog inside the viewer is that dialog's`, () => {
    const { v, p, pushed } = stackedViewer({ picker });
    type(p, v.title, "New title");
    blur(p);
    const inner = v.box.append(p.el("dialog", { id: "inner" }));
    inner.showModal();
    for (const target of [inner, p.root]) {
      const e = press(p, "Escape", target);
      assert.equal(e.defaultPrevented, false);
    }
    assert.equal(v.ask.shown, undefined);
    assert.deepEqual(pushed, []);
  });
}

test("picker viewer in stacked dialogs: with nothing typed Escape closes the viewer alone", () => {
  const { v, p, pushed } = stackedViewer({ picker: true });
  const e = press(p, "Escape", v.close);
  assert.equal(e.defaultPrevented, true, "or the host dialog closes with it");
  assert.deepEqual(pushed, [["viewer_keydown", "Escape"]]);
});

test("picker viewer in stacked dialogs: Escape typed in a field closes nothing", () => {
  const { v, p, pushed } = stackedViewer({ picker: true });
  type(p, v.comment, "draft");
  const e = press(p, "Escape");
  assert.equal(e.defaultPrevented, true, "or the host dialog closes over the text");
  assert.equal(v.ask.shown, undefined);
  assert.deepEqual(pushed, []);
});

// The focused control left the page, so the key comes from <body>.
test("in stacked dialogs: an arrow from <body> steps, or asks first", () => {
  const { v, p, pushed } = stackedViewer();
  press(p, "ArrowRight", p.root);
  assert.deepEqual(pushed, [["viewer_keydown", "ArrowRight"]]);
  type(p, v.title, "New title");
  blur(p);
  press(p, "ArrowLeft", p.root);
  assert.equal(v.ask.modal, true);
  answer(p, v, "leave");
  assert.deepEqual(pushed, [["viewer_keydown", "ArrowRight"], ["viewer_keydown", "ArrowLeft"]]);
});

test("in stacked dialogs: Escape from <body> with unsaved text asks", () => {
  const { v, p, pushed } = stackedViewer();
  type(p, v.title, "New title");
  blur(p);
  const e = press(p, "Escape", p.root);
  assert.equal(v.ask.modal, true);
  assert.equal(e.defaultPrevented, true);
  assert.deepEqual(pushed, []);
});

test("gallery in stacked dialogs: an arrow from <body> slides", () => {
  const { v, p } = setup();
  stacked(p, v);
  const g = mountGallery(p, v);
  press(p, "ArrowRight", p.root);
  assert.deepEqual(g.steps, [1]);
});

test("a dialog opened over the host keeps the keys from <body>, wherever it sits", () => {
  const { v, p, pushed } = stackedViewer();
  type(p, v.title, "New title");
  blur(p);
  // First in the page, last opened.
  const over = p.el("dialog", { id: "over" });
  over.parentElement = p.root;
  p.root.children.unshift(over);
  over.showModal();
  for (const key of ["ArrowRight", "Escape"]) press(p, key, p.root);
  assert.equal(v.ask.shown, undefined);
  assert.deepEqual(pushed, []);
});

test("a dialog opened inside the viewer keeps the arrows from <body>", () => {
  const { v, p, pushed } = stackedViewer();
  v.box.append(p.el("dialog", { id: "inner" })).showModal();
  press(p, "ArrowRight", p.root);
  assert.deepEqual(pushed, []);
});

// ── What is forgotten, and what stays ─────────────────────────────────────

test("fields that left the page are dropped", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  v.metaForm.remove();
  p.guard.unsaved(v.viewer);
  assert.equal(v.viewer._pkViewerFields.length, 0);
});

test("a saved checkbox is forgotten, not only re-baselined text", () => {
  const { v, p } = setup();
  const box = v.metaForm.append(p.el("input", { type: "checkbox", name: "featured" }));
  box.checked = true;
  p.dispatch(box, "input");
  assert.equal(p.guard.unsaved(v.viewer), true);
  submit(p, v.metaForm);
  savedSignal(p, "meta-form");
  assert.equal(p.guard.unsaved(v.viewer), false);
});

test("Leave does nothing once the viewer shows another file", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  p.dispatch(v.close, "click");
  v.viewer.setAttribute("data-viewer-file", "file-2");
  answer(p, v, "leave");
  assert.equal(v.close.went, 0);
});

test("lightbox: another file starts clean", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  l.viewer.setAttribute("data-viewer-file", "u2");
  l.hook.updated();
  assert.equal(p.guard.unsaved(l.viewer), false);
});

test("lightbox: once destroyed it no longer answers Escape", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  blur(p);
  l.hook.destroyed();
  assert.equal(press(p, "Escape", p.root).defaultPrevented, false);
});

test("gallery: once destroyed a drag in progress asks nothing", () => {
  const { v, p } = setup();
  const g = mountGallery(p, v);
  type(p, v.title, "New title");
  g.options().canStart({ type: "pointerdown", clientX: 200, clientY: 100, pointerId: 1 });
  g.hook.destroyed();
  g.pointer("pointerup", 90, 100);
  assert.equal(v.ask.shown, undefined);
});

test("while the gallery strip is on screen and the slide was sent, the leave is already under way", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  v.viewer._pkGallery = { isShown: () => true };
  v.viewer._pkSlidePending = true; // gallery_go is out; the patch is coming
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 1);
});

test("a strip on screen but not yet sent still counts what was typed", () => {
  const { v, p } = setup();
  type(p, v.title, "New title");
  v.viewer._pkGallery = { isShown: () => true };
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 0, "the close asks first");
  assert.equal(v.ask.modal, true);
});

test("line endings alone are not a change", () => {
  const { v, p } = setup();
  v.editBody.defaultValue = "a\r\nb";
  type(p, v.editBody, "a\nb");
  assert.equal(p.guard.unsaved(v.viewer), false);
});

// ── Review fixes: stacked lightbox, nested dialogs, lifecycle & hit-test ──

test("lightbox updated(): restores stripped open attr without re-calling showModal and still syncs", () => {
  const p = boot();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  let showCalls = 0;
  l.viewer.showModal = () => { showCalls++; throw new Error("InvalidStateError"); };
  // Simulate LiveView morphdom stripping `open` when `data-viewer-file` changes
  l.viewer.removeAttribute("open");
  l.viewer.setAttribute("data-viewer-file", "u2");
  assert.doesNotThrow(() => l.hook.updated());
  assert.equal(showCalls, 0, "already :modal — must not call showModal()");
  assert.equal(l.viewer.hasAttribute("open"), true, "open attribute restored");
  assert.equal(p.guard.unsaved(l.viewer), false, "guard.sync still ran for the new file");
});

test("lightbox stacked over an earlier dialog: Escape from <body> still asks", () => {
  const p = boot();
  const earlier = p.root.append(p.el("dialog", { id: "earlier" }));
  earlier.showModal();
  const l = lightbox(p);
  type(p, l.comment, "draft");
  blur(p);
  const e = press(p, "Escape", p.root);
  assert.equal(e.defaultPrevented, true);
  assert.equal(l.ask.modal, true, "lightbox is on top, so Escape from <body> asks");
  assert.deepEqual(l.pushed, []);
});

test("non-picker viewer with nothing typed: Escape in an upper dialog does not close the viewer underneath", () => {
  const { v, p, pushed } = setup();
  const over = p.root.append(p.el("dialog", { id: "confirm" }));
  over.showModal();
  press(p, "Escape", over);
  press(p, "Escape", p.root);
  assert.deepEqual(pushed, []);
});

test("non-picker viewer inside a host dialog: Escape is prevented from leaking to the host", () => {
  const { v, p, pushed } = stackedViewer({ picker: false });
  // Untouched: closes the viewer alone, preventing the host dialog's Escape close.
  const e1 = press(p, "Escape", v.close);
  assert.equal(e1.defaultPrevented, true);
  assert.deepEqual(pushed, [["viewer_keydown", "Escape"]]);

  // Focused in a text field with unsaved text: prevents leaking Escape to host.
  type(p, v.comment, "draft");
  const e2 = press(p, "Escape", v.comment);
  assert.equal(e2.defaultPrevented, true);
  assert.equal(v.ask.shown, undefined);
  assert.deepEqual(pushed, [["viewer_keydown", "Escape"]]);
});

test("lightbox exposes _pkRefuseUnsaved for a nested PkDialog host and removes it on destroy", () => {
  const p = boot();
  const l = lightbox(p);
  assert.equal(typeof l.viewer._pkRefuseUnsaved, "function");
  assert.equal(l.viewer._pkRefuseUnsaved(), false);
  type(p, l.comment, "draft");
  assert.equal(l.viewer._pkRefuseUnsaved(), true);
  assert.equal(l.ask.modal, true);
  l.hook.destroyed();
  assert.equal(l.viewer._pkRefuseUnsaved, undefined);
});

test("saved() re-baselines checkbox, select, and implicit-type input controls", () => {
  const { v, p } = setup();
  const cb = v.metaForm.append(p.el("input", { type: "checkbox", name: "featured" }));
  const sel = v.metaForm.append(p.el("select", { name: "license" }));
  const optA = { selected: true, defaultSelected: true };
  const optB = { selected: false, defaultSelected: false };
  sel.options = [optA, optB];
  const bare = v.metaForm.append(p.el("input", { name: "credit" }));
  bare.defaultValue = "old";

  cb.checked = true;
  p.dispatch(cb, "change");
  optA.selected = false;
  optB.selected = true;
  p.dispatch(sel, "change");
  type(p, bare, "new");

  submit(p, v.metaForm);
  savedSignal(p, "meta-form");
  assert.equal(cb.defaultChecked, true);
  assert.equal(optB.defaultSelected, true);
  assert.equal(bare.defaultValue, "new");

  // Reverting back to the pre-save value now counts as unsaved!
  cb.checked = false;
  p.dispatch(cb, "change");
  assert.equal(p.guard.unsaved(v.viewer), true);
});

test("watchEditor MutationObserver disconnects on editor removal and viewer teardown", () => {
  const { v, p } = setup();
  let disconnects = 0;
  let lastCb = null;
  p.win.MutationObserver = function(cb) {
    lastCb = cb;
    return {
      observe() {},
      disconnect() { disconnects++; },
    };
  };
  const editor = v.editForm.append(p.el("div", { "phx-hook": "Leaf", "data-initial-markdown": "hi" }));
  const visual = editor.append(p.el("div", { "data-editor-visual": "" }));
  p.dispatch(visual, "focusin");
  assert.ok(editor._pkObserver);

  // Removing editor and firing observer callback disconnects itself.
  editor.remove();
  lastCb([]);
  assert.equal(disconnects, 1);
  assert.equal(editor._pkObserver, null);

  // Teardown also disconnects any still-connected editor observers.
  const editor2 = v.editForm.append(p.el("div", { "phx-hook": "Leaf", "data-initial-markdown": "hi" }));
  const visual2 = editor2.append(p.el("div", { "data-editor-visual": "" }));
  p.dispatch(visual2, "focusin");
  assert.ok(editor2._pkObserver);
  p.guard.teardown(v.viewer);
  assert.equal(disconnects, 2);
  assert.equal(editor2._pkObserver, null);
});

test("onTop handles null hit, non-dialog hit, and missing elementFromPoint safely", () => {
  const { v, p } = stackedViewer();
  p.doc.elementFromPoint = () => null;
  assert.equal(p.guard.keyElsewhere(v.viewer, p.root), true, "null hit is not on top");

  p.doc.elementFromPoint = () => p.root;
  assert.equal(p.guard.keyElsewhere(v.viewer, p.root), true, "root/backdrop hit is not on top");

  delete p.doc.elementFromPoint;
  assert.equal(p.guard.keyElsewhere(v.viewer, p.root), true, "missing elementFromPoint is not on top");
});

test("no-question fallback ignores rapid duplicate within 250ms and alt-click on link is not intercepted", () => {
  const { v, p } = setup();
  v.ask.remove();
  type(p, v.title, "New title");
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 0);
  p.clock.now += 100;
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 0, "within 250ms stays refused");
  p.clock.now += 300;
  p.dispatch(v.close, "click");
  assert.equal(v.close.went, 1, "after 250ms second attempt goes through");

  // Alt+click on an <a data-pk-leaves> is not stopped by the guard.
  const { v: v2, p: p2 } = setup();
  type(p2, v2.title, "Draft");
  const e = p2.dispatch(v2.storage, "click", { altKey: true });
  assert.equal(e.defaultPrevented, false);
  assert.equal(v2.ask.shown, undefined);
});

// ── This pass: host-dialog handoff, stay echo across files, date input ────

test("the div/popover viewer exposes _pkRefuseUnsaved for a host PkDialog and removes it on destroy", () => {
  const { v, p, hook } = setup();
  assert.equal(typeof v.viewer._pkRefuseUnsaved, "function");
  assert.equal(v.viewer._pkRefuseUnsaved(), false);
  type(p, v.comment, "draft");
  assert.equal(v.viewer._pkRefuseUnsaved(), true, "a host closing over it is held");
  assert.equal(v.ask.modal, true);
  hook.destroyed();
  assert.equal(v.viewer._pkRefuseUnsaved, undefined);
});

test("a 'stay' answered on one file does not swallow the first Escape on the next", () => {
  const { v, p, hook, pushed } = setup();
  type(p, v.title, "New title");
  p.dispatch(v.close, "click");
  assert.equal(v.ask.modal, true);
  answer(p, v, "stay");
  assert.equal(v.ask.modal, false);
  // The viewer steps to another file; the patch re-renders (the fields are
  // re-tracked only when typed into again) and updated() syncs.
  v.viewer.setAttribute("data-viewer-file", "file-2");
  hook.updated();
  type(p, v.title, "New title on file 2");
  blur(p);
  const e = press(p, "Escape");
  assert.equal(e.defaultPrevented, true);
  assert.equal(v.ask.modal, true, "asks again on the new file instead of eating the Escape");
  assert.deepEqual(pushed, []);
});

test("a date input's own value event counts though a script dispatches it", () => {
  const { v, p } = setup();
  const dateField = p.el("input", { type: "text", name: "details[en][date]", "data-date-value": "" });
  v.metaForm.append(dateField);
  dateField.value = "2026-12-03";
  p.dispatch(dateField, "input", { isTrusted: false });
  assert.equal(p.guard.unsaved(v.viewer), true);
  // Any other scripted event still does not.
  const other = p.el("input", { type: "text", name: "details[en][other]" });
  v.metaForm.append(other);
  other.value = "x";
  p.dispatch(other, "input", { isTrusted: false });
  other.remove();
  assert.equal(p.guard.unsaved(v.viewer), true, "only the date field is tracked");
  assert.equal(v.viewer._pkViewerFields.includes(other), false);
});

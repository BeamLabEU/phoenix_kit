"use strict";

// A small DOM for tests that need real event flow: capture on window, then
// document, then the ancestors, the target, and bubbling back up; a click's
// default action (a link, a submit button); focus; <dialog> showModal/close.
// Selectors: comma lists of compound simple selectors (tag, #id, .class,
// [attr], [attr="value"]), no combinators.
//
//   const { createDom } = require("./support/mini_dom.cjs");
//   const dom = createDom();
//   const btn = dom.el("button", { "phx-click": "go" }, "Go");
//   dom.body.appendChild(btn);

function parseSelector(sel) {
  return sel.split(",").map((part) => {
    const s = part.trim();
    const out = { tag: null, id: null, classes: [], attrs: [] };
    const re = /([a-zA-Z][\w-]*)|#([\w-]+)|\.([\w-]+)|\[([\w-]+)(?:="([^"]*)")?\]/g;
    let m;
    while ((m = re.exec(s))) {
      if (m[1]) out.tag = m[1].toUpperCase();
      else if (m[2]) out.id = m[2];
      else if (m[3]) out.classes.push(m[3]);
      else out.attrs.push({ name: m[4], value: m[5] });
    }
    return out;
  });
}

function createDom() {
  const log = [];
  let activeElement = null;
  let topLayer = [];

  class Event {
    constructor(type, init) {
      init = init || {};
      this.type = type;
      this.bubbles = !!init.bubbles;
      this.cancelable = init.cancelable !== false;
      this.detail = init.detail || 0;
      this.key = init.key;
      this.repeat = !!init.repeat;
      this.relatedTarget = init.relatedTarget || null;
      this.button = init.button || 0;
      this.ctrlKey = !!init.ctrlKey;
      this.metaKey = !!init.metaKey;
      this.shiftKey = !!init.shiftKey;
      this.altKey = !!init.altKey;
      this.defaultPrevented = false;
      this._stop = false;
      this._stopNow = false;
    }
    preventDefault() { if (this.cancelable) this.defaultPrevented = true; }
    stopPropagation() { this._stop = true; }
    stopImmediatePropagation() { this._stop = true; this._stopNow = true; }
  }

  function CustomEvent(type, init) {
    const e = new Event(type, init);
    e.detail = init && init.detail;
    return e;
  }

  class Target {
    constructor() { this._listeners = []; }
    addEventListener(type, fn, opts) {
      const capture = opts === true || !!(opts && opts.capture);
      if (this._listeners.some((l) => l.type === type && l.fn === fn && l.capture === capture)) return;
      this._listeners.push({ type, fn, capture });
    }
    removeEventListener(type, fn, opts) {
      const capture = opts === true || !!(opts && opts.capture);
      this._listeners = this._listeners.filter((l) => !(l.type === type && l.fn === fn && l.capture === capture));
    }
    _fire(e, phase) {
      e.currentTarget = this;
      for (const l of this._listeners.slice()) {
        if (l.type !== e.type) continue;
        if (phase === "capture" && !l.capture) continue;
        if (phase === "bubble" && l.capture) continue;
        l.fn.call(this, e);
        if (e._stopNow) return;
      }
    }
    dispatchEvent(e) {
      e.target = this;
      const path = [];
      for (let n = this.parentNode; n; n = n.parentNode) path.push(n);
      if (this !== window && path[path.length - 1] === document) path.push(window);
      const down = path.slice().reverse();
      for (const n of down) { n._fire(e, "capture"); if (e._stop) break; }
      if (!e._stop) this._fire(e, "target");
      if (!e._stop && e.bubbles) for (const n of path) { n._fire(e, "bubble"); if (e._stop) break; }
      if (!e.defaultPrevented && this._default) this._default(e);
      return !e.defaultPrevented;
    }
  }

  class Element extends Target {
    constructor(tag) {
      super();
      this.tagName = tag.toUpperCase();
      this.attributes = new Map();
      this.children = [];
      this.parentNode = null;
      this._text = "";
      this.open = false;
      this.disabled = false;
      const self = this;
      this.classList = {
        add(...c) { const s = self._classes(); c.forEach((x) => s.add(x)); self.className = [...s].join(" "); },
        remove(...c) { const s = self._classes(); c.forEach((x) => s.delete(x)); self.className = [...s].join(" "); },
        contains(c) { return self._classes().has(c); },
        toggle(c, on) { (on === undefined ? !this.contains(c) : on) ? this.add(c) : this.remove(c); },
      };
    }
    _classes() { return new Set((this.getAttribute("class") || "").split(/\s+/).filter(Boolean)); }
    get className() { return this.getAttribute("class") || ""; }
    set className(v) { this.setAttribute("class", v); }
    get id() { return this.getAttribute("id") || ""; }
    set id(v) { this.setAttribute("id", v); }
    get type() { return this.getAttribute("type") || (this.tagName === "BUTTON" ? "submit" : ""); }
    set type(v) { this.setAttribute("type", v); }
    get textContent() { return this._text + this.children.map((c) => c.textContent).join(""); }
    set textContent(v) { this._text = String(v); this.children.forEach((c) => (c.parentNode = null)); this.children = []; }
    get isConnected() { let n = this; while (n.parentNode) n = n.parentNode; return n === document; }
    get parentElement() { return this.parentNode instanceof Element ? this.parentNode : null; }
    getAttribute(k) { return this.attributes.has(k) ? this.attributes.get(k) : null; }
    setAttribute(k, v) { this.attributes.set(k, String(v)); }
    removeAttribute(k) { this.attributes.delete(k); }
    hasAttribute(k) { return this.attributes.has(k); }
    getAttributeNames() { return [...this.attributes.keys()]; }
    appendChild(c) { if (c.parentNode) c.remove(); c.parentNode = this; this.children.push(c); return c; }
    remove() {
      if (!this.parentNode) return;
      const kids = this.parentNode.children;
      kids.splice(kids.indexOf(this), 1);
      this.parentNode = null;
    }
    contains(n) { for (; n; n = n.parentNode) if (n === this) return true; return false; }
    matches(sel) {
      return parseSelector(sel).some((s) =>
        (!s.tag || s.tag === this.tagName) &&
        (!s.id || s.id === this.id) &&
        s.classes.every((c) => this.classList.contains(c)) &&
        s.attrs.every((a) => this.hasAttribute(a.name) && (a.value === undefined || this.getAttribute(a.name) === a.value)));
    }
    closest(sel) { for (let n = this; n instanceof Element; n = n.parentNode) if (n.matches(sel)) return n; return null; }
    querySelectorAll(sel) {
      const out = [];
      const walk = (n) => n.children.forEach((c) => { if (c.matches(sel)) out.push(c); walk(c); });
      walk(this);
      return out;
    }
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
    // Nothing renders under `hidden` or inside a closed <details> but its summary.
    getClientRects() {
      for (let n = this; n instanceof Element; n = n.parentNode) {
        if (n.hidden) return [];
        const p = n.parentNode;
        if (p instanceof Element && p.tagName === "DETAILS" && !p.open && n.tagName !== "SUMMARY") return [];
      }
      return [{}];
    }
    focus() {
      if (activeElement === this) return;
      const prev = activeElement;
      activeElement = this;
      if (prev) prev.dispatchEvent(new Event("focusout", { bubbles: true, relatedTarget: this }));
    }
    blur() {
      if (activeElement !== this) return;
      activeElement = null;
      this.dispatchEvent(new Event("focusout", { bubbles: true, relatedTarget: null }));
    }
    click(init) {
      if (this.disabled) return;
      this.dispatchEvent(new Event("click", Object.assign({ bubbles: true }, init || {})));
    }
    showModal() { this.open = true; this.setAttribute("open", ""); topLayer.push(this); }
    close() {
      if (!this.open) return;
      this.open = false;
      this.removeAttribute("open");
      topLayer = topLayer.filter((d) => d !== this);
      this.dispatchEvent(new Event("close"));
    }
    // A link: a plain click navigates; a middle click (auxclick, button 1) or
    // a Ctrl/Meta/Shift click opens a new tab.
    _default(e) {
      const href = this.tagName === "A" && this.getAttribute("href");
      if (e.type === "auxclick" && e.button === 1 && href) log.push("newtab " + href);
      if (e.type !== "click") return;
      if (href) log.push((e.ctrlKey || e.metaKey || e.shiftKey ? "newtab " : "navigate ") + href);
      if (this.tagName === "BUTTON" && this.type === "submit") {
        const form = this.closest("form");
        if (form) log.push("submit " + (form.id || "form"));
      }
    }
  }

  const window = new Target();
  const document = new Target();
  document.documentElement = new Element("html");
  document.documentElement.parentNode = document;
  document.head = document.documentElement.appendChild(new Element("head"));
  document.body = document.documentElement.appendChild(new Element("body"));
  document.createElement = (t) => new Element(t);
  document.getElementById = (id) => document.documentElement.querySelector("#" + id);
  document.querySelector = (s) => document.documentElement.querySelector(s);
  document.querySelectorAll = (s) => document.documentElement.querySelectorAll(s);
  Object.defineProperty(document, "activeElement", { get: () => activeElement || document.body });

  function el(tag, attrs, text) {
    const e = new Element(tag);
    Object.entries(attrs || {}).forEach(([k, v]) => e.setAttribute(k, v));
    if (text) e.textContent = text;
    return e;
  }

  function key(target, k, init) {
    const e = new Event("keydown", Object.assign({ bubbles: true, key: k }, init || {}));
    target.dispatchEvent(e);
    return e;
  }

  function auxclick(target, init) {
    const e = new Event("auxclick", Object.assign({ bubbles: true, button: 1 }, init || {}));
    target.dispatchEvent(e);
    return e;
  }

  function pointerdown(target) {
    target.dispatchEvent(new Event("pointerdown", { bubbles: true }));
  }

  // A detached node has no ancestors, so its events never reach document.
  // A browser still delivers the focusout from a node removed while focused.
  function bubble(target, type, init) {
    const e = new Event(type, Object.assign({ bubbles: true }, init || {}));
    e.target = target;
    document._fire(e, "bubble");
    return e;
  }

  return { window, document, body: document.body, el, key, pointerdown, auxclick, bubble, log, Event, CustomEvent, topLayer: () => topLayer };
}

module.exports = { createDom };

"use strict";

// In-app confirmations in priv/static/assets/phoenix_kit.js: `data-confirm` /
// `data-pk-confirm` ask in the kit's own dialog (and every existing
// data-confirm is upgraded), and the two-step button (`data-pk-two-step`,
// core's `<.confirm_button>`). Real event flow through a small DOM: the
// "LiveView" and "phoenix_html" below are window bubble listeners, as theirs
// are.
//
// Run: mix test.js

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const { createDom } = require("./support/mini_dom.cjs");

const noop = () => {};
const dom = createDom();
const { window, document, body, el, key, pointerdown, auxclick, bubble, log } = dom;
const opened = [];

const storage = { getItem: () => null, setItem: noop, removeItem: noop, key: () => null, length: 0 };
Object.assign(window, {
  PhoenixKitHooks: {},
  matchMedia: () => ({ matches: false, addEventListener: noop, removeEventListener: noop }),
  localStorage: storage,
  sessionStorage: storage,
  location: { href: "http://localhost/", reload: noop, pathname: "/" },
  navigator: { userAgent: "node" },
  document,
  setTimeout,
  clearTimeout,
  requestAnimationFrame: (fn) => fn(),
  open: (...args) => { opened.push(args); },
});
document.readyState = "complete";
document.createTextNode = (t) => ({ textContent: t });
global.window = window;
global.document = document;
global.localStorage = storage;
global.sessionStorage = storage;
global.CustomEvent = dom.CustomEvent;

const { pkConfirmWords } = require("../../priv/static/assets/phoenix_kit.js");

// What LiveView does on a click: pushes the phx-click of the closest
// element carrying one, with its phx-value-*.
const pushed = [];
window.addEventListener("click", (e) => {
  const t = e.target.closest("[phx-click]");
  if (!t) return;
  const values = {};
  for (const [k, v] of t.attributes) if (k.startsWith("phx-value-")) values[k.slice(10)] = v;
  pushed.push({ event: t.getAttribute("phx-click"), values });
});

// phoenix_html: `phoenix.link.click` on each ancestor, its window.confirm on
// data-confirm, and a data-method link turned into a form post.
const nativeAsked = [];
window.addEventListener("click", (e) => {
  if (e.defaultPrevented) return;
  for (let n = e.target; n && n.getAttribute; n = n.parentNode) {
    const ev = new dom.Event("phoenix.link.click", { bubbles: true, cancelable: true });
    if (!n.dispatchEvent(ev)) { e.preventDefault(); e.stopImmediatePropagation(); return; }
    if (n.getAttribute("data-method") && n.getAttribute("data-to")) {
      log.push(n.getAttribute("data-method") + " " + n.getAttribute("data-to"));
      e.preventDefault();
      return;
    }
  }
});
window.addEventListener("phoenix.link.click", (e) => {
  const message = e.target.getAttribute("data-confirm");
  if (message) nativeAsked.push(message);
});

function reset() {
  pushed.length = 0;
  nativeAsked.length = 0;
  log.length = 0;
  opened.length = 0;
  body.children.slice().forEach((c) => c.remove());
  document.documentElement.removeAttribute("lang");
  document.documentElement.removeAttribute("data-pk-native-confirm");
}

const dialog = () => document.querySelector("[data-pk-confirm-dialog]");
const okBtn = () => dialog().querySelector("[data-pk-confirm-ok]");
const cancelBtn = () => dialog().querySelector("[data-pk-confirm-cancel]");

// ── data-confirm ─────────────────────────────────────────────────────────────

test("a phx-click with data-confirm fires only after the in-app confirm", () => {
  reset();
  const btn = body.appendChild(el("button", { type: "button", "phx-click": "delete", "phx-value-uuid": "u1", "data-confirm": "Delete it?" }));
  btn.click({ detail: 1 });
  assert.deepEqual(pushed, [], "nothing reaches LiveView on the first click");
  assert.ok(dialog(), "the kit's dialog is open");
  assert.equal(dialog().open, true);
  assert.equal(dialog().querySelector("h3").textContent, "Delete it?");
  assert.equal(document.activeElement, cancelBtn(), "Cancel has focus");

  okBtn().click();
  assert.deepEqual(pushed, [{ event: "delete", values: { uuid: "u1" } }]);
  assert.deepEqual(nativeAsked, [], "phoenix_html never asks through the browser");
  assert.equal(dialog(), null, "the dialog is gone");
  assert.equal(document.activeElement, btn, "focus is back on the trigger");
});

test("Cancel, Escape and the backdrop abort", () => {
  reset();
  const btn = body.appendChild(el("button", { type: "button", "phx-click": "delete", "data-pk-confirm": "Sure?" }));

  btn.click();
  cancelBtn().click();
  assert.equal(dialog(), null);

  btn.click();
  const esc = key(cancelBtn(), "Escape");
  assert.equal(esc.defaultPrevented, true);
  assert.equal(dialog(), null);

  btn.click();
  dialog().click();
  assert.equal(dialog(), null);

  assert.deepEqual(pushed, []);
  assert.equal(document.activeElement, btn);
});

test("an Escape in the dialog does not reach a window keydown binding", () => {
  reset();
  const seen = [];
  const onKey = (e) => seen.push(e.key);
  window.addEventListener("keydown", onKey);
  const btn = body.appendChild(el("button", { type: "button", "data-confirm": "Sure?" }));
  btn.click();
  key(cancelBtn(), "Escape");
  window.removeEventListener("keydown", onKey);
  assert.deepEqual(seen, []);
});

test("a click in the dialog is not one away from what is around the trigger", () => {
  reset();
  const btn = body.appendChild(el("button", { type: "button", "phx-click": "delete", "data-confirm": "Sure?" }));
  const heard = [];
  // LiveView's phx-click-away is a window bubble listener.
  const away = (e) => heard.push(e.target);
  window.addEventListener("click", away);
  btn.click();
  dialog().querySelector("h3").click();
  assert.ok(dialog(), "the question stays");
  cancelBtn().click();
  assert.deepEqual(heard, []);

  btn.click();
  okBtn().click();
  assert.deepEqual(heard, [btn], "only the confirmed click of the trigger itself");
  window.removeEventListener("click", away);
});

test("a data-confirm on a <form> is still asked, by the browser", () => {
  reset();
  const form = body.appendChild(el("form", { "data-confirm": "Send it?" }));
  const btn = form.appendChild(el("button", { type: "submit" }));
  btn.click();
  assert.equal(dialog(), null);
  assert.deepEqual(nativeAsked, ["Send it?"]);
});

test("a link navigates, a submit button submits, a data-method link posts — after confirm", () => {
  reset();
  const a = body.appendChild(el("a", { href: "/x", "data-confirm": "Leave?" }));
  a.click();
  assert.deepEqual(log, []);
  okBtn().click();
  assert.deepEqual(log, ["navigate /x"]);

  log.length = 0;
  const form = body.appendChild(el("form", { id: "f1" }));
  const submit = form.appendChild(el("button", { type: "submit", "data-confirm": "Send?" }));
  submit.click();
  assert.deepEqual(log, []);
  okBtn().click();
  assert.deepEqual(log, ["submit f1"]);

  log.length = 0;
  const m = body.appendChild(el("a", { href: "#", "data-method": "delete", "data-to": "/s/1", "data-csrf": "t", "data-confirm": "Sign out?" }));
  m.click();
  assert.deepEqual(log, []);
  okBtn().click();
  assert.deepEqual(log, ["delete /s/1"]);
  assert.deepEqual(nativeAsked, []);
});

test("a click on an icon inside the trigger asks for the trigger", () => {
  reset();
  const btn = body.appendChild(el("button", { type: "button", "phx-click": "go", "data-confirm": "Go?" }));
  const icon = btn.appendChild(el("span", { class: "hero-trash" }));
  icon.click();
  assert.ok(dialog());
  okBtn().click();
  assert.deepEqual(pushed.map((p) => p.event), ["go"]);
});

test("title, label, cancel and danger come from the trigger", () => {
  reset();
  const btn = body.appendChild(el("button", {
    type: "button",
    "data-confirm": "It goes for good.",
    "data-pk-confirm-title": "Delete forever?",
    "data-pk-confirm-label": "Delete forever",
    "data-pk-confirm-cancel": "Keep",
    "data-pk-confirm-danger": "",
  }));
  btn.click();
  assert.equal(dialog().querySelector("h3").textContent, "Delete forever?");
  assert.equal(dialog().querySelector("p").textContent, "It goes for good.");
  assert.equal(okBtn().textContent, "Delete forever");
  assert.equal(okBtn().className, "btn btn-error");
  assert.equal(cancelBtn().textContent, "Keep");
  const actions = okBtn().parentNode.children;
  assert.equal(actions[0], cancelBtn(), "Cancel left");
  assert.equal(actions[1], okBtn(), "confirm rightmost");
  cancelBtn().click();
});

test("a red trigger gets a red confirm; others a primary one", () => {
  reset();
  const red = body.appendChild(el("button", { class: "btn btn-sm text-error", "data-confirm": "x" }));
  red.click();
  assert.equal(okBtn().className, "btn btn-error");
  cancelBtn().click();
  const plain = body.appendChild(el("button", { class: "btn", "data-confirm": "x" }));
  plain.click();
  assert.equal(okBtn().className, "btn btn-primary");
  cancelBtn().click();
});

test("the page language picks the default words", () => {
  reset();
  document.documentElement.setAttribute("lang", "de-AT");
  const btn = body.appendChild(el("button", { "data-confirm": "x" }));
  btn.click();
  assert.equal(cancelBtn().textContent, "Abbrechen");
  assert.equal(okBtn().textContent, "Bestätigen");
  cancelBtn().click();
  document.documentElement.setAttribute("lang", "xx");
  btn.click();
  assert.equal(cancelBtn().textContent, "Cancel");
  cancelBtn().click();
});

test("<html data-pk-native-confirm> leaves plain data-confirm to the browser", () => {
  reset();
  document.documentElement.setAttribute("data-pk-native-confirm", "");
  const btn = body.appendChild(el("button", { "phx-click": "go", "data-confirm": "Native?" }));
  btn.click();
  assert.equal(dialog(), null);
  assert.deepEqual(nativeAsked, ["Native?"]);
  const pk = body.appendChild(el("button", { "phx-click": "go2", "data-pk-confirm": "Ours" }));
  pk.click();
  assert.ok(dialog(), "data-pk-confirm still asks in-app");
  cancelBtn().click();
});

test("inside a row menu: the menu is told to close, focus returns to its ⋮", () => {
  reset();
  const wrap = body.appendChild(el("div", { id: "m1", "data-row-menu-wrapper": "" }));
  const trigger = wrap.appendChild(el("button", { "data-row-menu-trigger": "" }));
  const menu = wrap.appendChild(el("ul", { id: "m1-content", "data-row-menu-content": "" }));
  const item = menu.appendChild(el("li")).appendChild(el("button", { "phx-click": "delete", "phx-value-id": "7", "data-confirm": "Delete?" }));
  let closed = 0;
  menu.addEventListener("pk:confirm-open", () => closed++);
  item.click();
  assert.equal(closed, 1);
  okBtn().click();
  assert.equal(document.activeElement, trigger);
  assert.deepEqual(pushed, [{ event: "delete", values: { id: "7" } }]);
});

test("a trigger replaced while the dialog was open is found again by id", () => {
  reset();
  const btn = body.appendChild(el("button", { id: "b1", "phx-click": "go", "phx-value-id": "1", "data-confirm": "x" }));
  btn.click();
  btn.remove();
  const fresh = body.appendChild(el("button", { id: "b1", "phx-click": "go", "phx-value-id": "1", "data-confirm": "x" }));
  okBtn().click();
  assert.deepEqual(pushed, [{ event: "go", values: { id: "1" } }]);
  assert.equal(document.activeElement, fresh, "focus goes to the new node");
});

test("a trigger patched to do something else while the dialog was open does nothing", () => {
  reset();
  const btn = body.appendChild(el("button", { id: "b2", "phx-click": "delete", "phx-value-uuid": "u1", "data-confirm": "Delete u1?" }));
  btn.click();
  btn.setAttribute("phx-value-uuid", "u2"); // the row under it changed
  okBtn().click();
  assert.deepEqual(pushed, [], "never runs an action the person did not confirm");

  btn.click();
  btn.remove();
  body.appendChild(el("button", { id: "b2", "phx-click": "archive", "phx-value-uuid": "u2", "data-confirm": "Delete u2?" }));
  okBtn().click();
  assert.deepEqual(pushed, []);

  const a = body.appendChild(el("a", { href: "/x/1", "data-confirm": "Leave?" }));
  a.click();
  a.setAttribute("href", "/x/2");
  okBtn().click();
  assert.deepEqual(log, []);
});

test("data-confirm on a wrapper: confirm runs the button that was clicked", () => {
  reset();
  const wrap = body.appendChild(el("div", { "data-confirm": "Delete?" }));
  const del = wrap.appendChild(el("button", { type: "button", "phx-click": "delete", "phx-value-id": "3" }));
  const icon = del.appendChild(el("span", { class: "hero-trash" }));
  icon.click();
  assert.ok(dialog());
  assert.deepEqual(pushed, []);
  okBtn().click();
  assert.deepEqual(pushed, [{ event: "delete", values: { id: "3" } }]);
  assert.equal(document.activeElement, del, "focus back on the button clicked");

  const plain = wrap.appendChild(el("span", {}, "text"));
  let wrapClicks = 0;
  wrap.addEventListener("click", () => wrapClicks++);
  plain.click();
  okBtn().click();
  assert.equal(wrapClicks, 1, "a click on no control replays on the wrapper");
});

test("a middle click on a data-confirm link asks, then opens a new tab", () => {
  reset();
  const a = body.appendChild(el("a", { href: "/admin/x", "data-confirm": "Open?" }));
  const e = auxclick(a);
  assert.equal(e.defaultPrevented, true, "no tab opens before the answer");
  assert.deepEqual(log, []);
  assert.ok(dialog());
  okBtn().click();
  assert.deepEqual(opened, [["/admin/x", "_blank", "noopener"]]);
  assert.deepEqual(log, [], "the current tab stays");

  auxclick(a);
  cancelBtn().click();
  assert.equal(opened.length, 1);

  const right = auxclick(a, { button: 2 });
  assert.equal(right.defaultPrevented, false, "a right button is not ours");
  assert.equal(dialog(), null);
});

test("Ctrl/Meta/Shift-click on a data-confirm link opens it the way asked after confirm", () => {
  reset();
  const a = body.appendChild(el("a", { href: "/y", "data-confirm": "Open?" }));
  for (const mod of ["ctrlKey", "metaKey", "shiftKey"]) {
    opened.length = 0;
    a.click({ [mod]: true });
    assert.deepEqual(log, [], mod + ": nothing before the answer");
    okBtn().click();
    assert.deepEqual(opened, [["/y", "_blank", "noopener"]], mod);
    assert.deepEqual(log, [], mod + ": not in the current tab");
  }
  // A data-method link or a "#" link has nothing to open in a tab: replayed.
  const m = body.appendChild(el("a", { href: "#", "data-method": "delete", "data-to": "/s/1", "data-confirm": "Sign out?" }));
  opened.length = 0;
  m.click({ ctrlKey: true });
  okBtn().click();
  assert.deepEqual(opened, []);
  assert.deepEqual(log, ["delete /s/1"]);
});

test("Alt-click on a data-confirm link is left to the browser", () => {
  reset();
  const a = body.appendChild(el("a", { href: "/y", "data-confirm": "Open?" }));
  a.click({ altKey: true });
  assert.equal(dialog(), null);
  assert.deepEqual(log, ["navigate /y"]);
  assert.deepEqual(opened, []);

  const method = body.appendChild(el("a", { href: "#", "data-method": "delete", "data-to": "/s/1", "data-confirm": "Sign out?" }));
  method.click({ altKey: true });
  assert.ok(dialog(), "a data-method link has no browser alt action");
  cancelBtn().click();

  const btn = body.appendChild(el("button", { type: "button", "phx-click": "go", "data-confirm": "Go?" }));
  btn.click({ altKey: true });
  assert.ok(dialog(), "Alt is not a way past a button");
  cancelBtn().click();
  assert.deepEqual(pushed, []);
});

test("Alt-click still asks where the click does more than the browser's save", async () => {
  reset();
  // LiveView runs a phx-click whatever the modifier.
  const act = body.appendChild(el("a", { href: "/items/1", "phx-click": "delete", "data-confirm": "Delete it?" }));
  act.click({ altKey: true });
  assert.ok(dialog(), "an anchor with a phx-click");
  cancelBtn().click();

  // LiveView navigates on an Alt+click of its own links.
  const live = body.appendChild(el("a", { href: "/admin/x", "data-phx-link": "redirect", "data-phx-link-state": "push", "data-confirm": "Leave?" }));
  live.click({ altKey: true });
  assert.ok(dialog(), "a LiveView link");
  cancelBtn().click();

  const row = body.appendChild(el("a", { href: "/row/1" }));
  const inner = row.appendChild(el("button", { type: "button", "phx-click": "delete", "data-confirm": "Delete?" }));
  inner.click({ altKey: true });
  assert.ok(dialog(), "a button inside a link");
  cancelBtn().click();

  const wrap = body.appendChild(el("div", { "phx-click": "pick" }));
  const within = wrap.appendChild(el("a", { href: "/y", "data-confirm": "Open?" }));
  within.click({ altKey: true });
  assert.ok(dialog(), "a link inside a phx-click");
  cancelBtn().click();

  assert.deepEqual(pushed, []);
  assert.deepEqual(log, []);

  const step = body.appendChild(el("a", { href: "/z", "phx-click": "trash", "data-pk-two-step": "Sure?" }));
  step.click({ altKey: true, detail: 1 });
  assert.equal(step.hasAttribute("data-pk-armed"), true, "a two-step link arms, it does not fire");
  assert.deepEqual(pushed, []);
  assert.deepEqual(log, []);
});

test("focus returns to the summary when a patch closed the <details> holding the trigger", () => {
  reset();
  const details = body.appendChild(el("details"));
  details.open = true;
  const summary = details.appendChild(el("summary", {}, "More"));
  const btn = details.appendChild(el("div")).appendChild(el("button", { "phx-click": "go", "data-confirm": "Go?" }));
  btn.click();
  details.open = false; // a patch closed it under the dialog
  cancelBtn().click();
  assert.equal(document.activeElement, summary);
});

test("focus returns to a visible focusable ancestor of a hidden trigger", () => {
  reset();
  const card = body.appendChild(el("div", { tabindex: "-1" }));
  const box = card.appendChild(el("div"));
  const btn = box.appendChild(el("button", { "data-confirm": "Go?" }));
  btn.click();
  box.hidden = true;
  cancelBtn().click();
  assert.equal(document.activeElement, card);
});

test("the default words match the .po translations of Cancel and Confirm", () => {
  const dir = path.join(__dirname, "..", "..", "priv", "gettext");
  const msg = (po, id) => {
    const m = po.match(new RegExp('\\nmsgid "' + id + '"\\nmsgstr "([^"]*)"'));
    return m && m[1];
  };
  for (const lang of Object.keys(pkConfirmWords)) {
    if (lang === "en") continue;
    const po = fs.readFileSync(path.join(dir, lang, "LC_MESSAGES", "default.po"), "utf8");
    assert.deepEqual(pkConfirmWords[lang], [msg(po, "Cancel"), msg(po, "Confirm")], lang);
  }
  const langs = fs.readdirSync(dir).filter((d) => fs.statSync(path.join(dir, d)).isDirectory());
  assert.deepEqual(Object.keys(pkConfirmWords).sort(), langs.sort(), "every kit language has its words");
});

// ── two-step ────────────────────────────────────────────────────────────────

function twoStep(attrs) {
  const b = el("button", Object.assign({ type: "button", "phx-click": "trash", "phx-value-uuid": "u9", "data-pk-two-step": "Confirm? Move to trash" }, attrs || {}));
  b.appendChild(el("span", { "data-pk-two-step-armed": "" }, "Confirm?"));
  return body.appendChild(b);
}

function liveText() {
  const live = document.querySelector("[data-pk-two-step-live]");
  return live ? live.textContent : "";
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

test("first click arms, a later second click fires", async () => {
  reset();
  const b = twoStep();
  b.click({ detail: 1 });
  assert.equal(b.hasAttribute("data-pk-armed"), true);
  assert.deepEqual(pushed, []);
  assert.equal(liveText(), "Confirm? Move to trash", "announced");
  await sleep(380);
  b.click({ detail: 1 });
  assert.equal(b.hasAttribute("data-pk-armed"), false);
  assert.deepEqual(pushed, [{ event: "trash", values: { uuid: "u9" } }]);
  assert.equal(liveText(), "");
});

test("a double-click arms and does not fire", async () => {
  reset();
  const b = twoStep();
  b.click({ detail: 1 });
  b.click({ detail: 2 });
  assert.deepEqual(pushed, []);
  assert.equal(b.hasAttribute("data-pk-armed"), true);
  await sleep(380);
  b.click({ detail: 2 }); // a slow double-click's second half
  assert.deepEqual(pushed, []);
  b.click({ detail: 1 });
  assert.equal(pushed.length, 1);
});

test("the second click of a double-click on a disarmed button does not arm", () => {
  reset();
  const b = twoStep();
  b.click({ detail: 2 });
  assert.equal(b.hasAttribute("data-pk-armed"), false);
  assert.deepEqual(pushed, []);
});

test("Escape disarms and is not passed on", () => {
  reset();
  const b = twoStep();
  b.focus();
  b.click();
  const e = key(b, "Escape");
  assert.equal(e.defaultPrevented, true);
  assert.equal(b.hasAttribute("data-pk-armed"), false);
});

test("focus or a press elsewhere disarms; a press on the button does not", () => {
  reset();
  const b = twoStep();
  const other = body.appendChild(el("button"));
  b.focus();
  b.click();
  pointerdown(b);
  assert.equal(b.hasAttribute("data-pk-armed"), true);
  other.focus();
  assert.equal(b.hasAttribute("data-pk-armed"), false);
  b.click();
  pointerdown(other);
  assert.equal(b.hasAttribute("data-pk-armed"), false);
});

test("the timeout disarms", async () => {
  reset();
  const b = twoStep({ "data-pk-two-step-timeout": "60" });
  b.click();
  await sleep(90);
  assert.equal(b.hasAttribute("data-pk-armed"), false);
  assert.deepEqual(pushed, []);
});

test("keyboard: Enter's click arms and fires; a held Enter does not repeat", async () => {
  reset();
  const b = twoStep();
  b.focus();
  b.click({ detail: 0 });
  assert.equal(b.hasAttribute("data-pk-armed"), true);
  const held = key(b, "Enter", { repeat: true });
  assert.equal(held.defaultPrevented, true, "a repeat makes no click");
  await sleep(380);
  b.click({ detail: 0 });
  assert.equal(pushed.length, 1);
});

test("arming another button disarms the first", () => {
  reset();
  const a = twoStep();
  const b = twoStep();
  a.click();
  b.click();
  assert.equal(a.hasAttribute("data-pk-armed"), false);
  assert.equal(b.hasAttribute("data-pk-armed"), true);
});

test("the click that arms closes no menu around it", () => {
  reset();
  const menu = body.appendChild(el("ul", { "data-row-menu-content": "" }));
  let menuClicks = 0;
  menu.addEventListener("click", () => menuClicks++);
  const b = menu.appendChild(el("button", { "phx-click": "x", "data-pk-two-step": "" }));
  b.appendChild(el("span", { "data-pk-two-step-armed": "" }, "Confirm?"));
  b.click();
  assert.equal(menuClicks, 0);
  assert.equal(liveText(), "Confirm?", "falls back to the armed label's text");
});

test("a patch that strips data-pk-armed does not make the second click re-arm", async () => {
  reset();
  const b = twoStep({ id: "ts1" });
  b.focus();
  b.click({ detail: 0 });
  b.removeAttribute("data-pk-armed"); // a patch without JS.ignore_attributes
  await sleep(380);
  b.click({ detail: 0 });
  assert.equal(pushed.length, 1, "the second Enter fires");
});

test("a patch that changes the target needs a fresh confirmation", async () => {
  reset();
  const b = twoStep({ id: "ts-changed" });
  b.click({ detail: 1 });
  b.setAttribute("phx-value-uuid", "other");
  await sleep(380);
  b.click({ detail: 1 });
  assert.deepEqual(pushed, []);
  assert.equal(b.hasAttribute("data-pk-armed"), true);
  await sleep(380);
  b.click({ detail: 1 });
  assert.deepEqual(pushed, [{ event: "trash", values: { uuid: "other" } }]);
});

test("a two-step button re-created under the same id keeps its armed state", async () => {
  reset();
  const b = twoStep({ id: "ts2" });
  b.click({ detail: 1 });
  b.remove();
  const fresh = twoStep({ id: "ts2" });
  assert.equal(fresh.hasAttribute("data-pk-armed"), false);
  await sleep(380);
  fresh.click({ detail: 1 });
  assert.deepEqual(pushed, [{ event: "trash", values: { uuid: "u9" } }]);
});

test("a mouse press on a replaced two-step button still confirms", async () => {
  reset();
  const b = twoStep({ id: "ts-mouse" });
  b.click({ detail: 1 });
  b.remove();
  const fresh = twoStep({ id: "ts-mouse" });
  await sleep(380);
  pointerdown(fresh);
  assert.equal(fresh.hasAttribute("data-pk-armed"), true, "the press adopts the replacement");
  fresh.click({ detail: 1 });
  assert.deepEqual(pushed, [{ event: "trash", values: { uuid: "u9" } }]);
});

test("focus moving onto a replaced two-step button keeps it armed", async () => {
  reset();
  const b = twoStep({ id: "ts-focus" });
  b.focus();
  b.click({ detail: 1 });
  b.remove();
  const fresh = twoStep({ id: "ts-focus" });
  bubble(b, "focusout", { relatedTarget: fresh });
  assert.equal(fresh.hasAttribute("data-pk-armed"), true);
  await sleep(380);
  pointerdown(fresh);
  fresh.click({ detail: 1 });
  assert.deepEqual(pushed, [{ event: "trash", values: { uuid: "u9" } }]);
});

test("a press elsewhere disarms a replaced two-step button", () => {
  reset();
  const b = twoStep({ id: "ts-away" });
  b.click({ detail: 1 });
  b.remove();
  const fresh = twoStep({ id: "ts-away" });
  const other = body.appendChild(el("button"));
  pointerdown(other);
  assert.equal(fresh.hasAttribute("data-pk-armed"), false);
  fresh.click({ detail: 1 });
  assert.deepEqual(pushed, [], "the press away started the confirmation over");
  assert.equal(fresh.hasAttribute("data-pk-armed"), true);
});

test("a middle click on a two-step link neither opens it nor arms", () => {
  reset();
  const a = body.appendChild(el("a", { href: "/z", "data-pk-two-step": "Sure?" }));
  const e = auxclick(a);
  assert.equal(e.defaultPrevented, true);
  assert.equal(a.hasAttribute("data-pk-armed"), false);
  assert.deepEqual(log, []);
});

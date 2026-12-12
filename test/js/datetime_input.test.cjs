"use strict";

// Tests for PkDateTimeInput in priv/static/assets/phoenix_kit.js, the hook
// behind <.datetime_input> / <.time_input>: the pure clock and zone helpers
// (DST boundaries through Node's ICU), the notice text, and the hook's
// commit/notice/list logic on fake elements (no DOM here). What needs a
// browser stays a live check: popover placement, focus and the calendar.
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

global.document = {
  documentElement: stubElement(),
  head: stubElement(),
  body: stubElement(),
  createElement: stubElement,
  createTextNode: () => ({}),
  getElementById: () => null,
  querySelector: () => null,
  querySelectorAll: () => [],
  addEventListener: noop,
  removeEventListener: noop,
  cookie: "",
};

const storage = { getItem: () => null, setItem: noop, removeItem: noop };

global.window = {
  addEventListener: noop,
  removeEventListener: noop,
  matchMedia: () => ({ matches: false, addEventListener: noop, removeEventListener: noop }),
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
if (typeof global.Event !== "function") global.Event = class { constructor(type) { this.type = type; } };

const {
  parseClock, formatClock, zoneOffset, wallToUtc, zoneDifference, zoneNoticeText, zoneClock,
} = require("../../priv/static/assets/phoenix_kit.js");

const utc = (s) => Date.parse(s);

// ── Clock ─────────────────────────────────────────────────────────────────

test("typed times read in every shape the moduledoc lists", () => {
  const cases = {
    "17:30": "17:30", "17.30": "17:30", "17h30": "17:30", "1730": "17:30", "930": "09:30",
    "17": "17:00", "0": "00:00", "5:30 pm": "17:30", "5pm": "17:00", "5:30 p.m.": "17:30",
    "12am": "00:00", "12 PM": "12:00", " 7:05 ": "07:05", "05:30 PM": "17:30",
    // seconds, as a pasted server value carries them, are dropped
    "17:30:00": "17:30", "17:30:59": "17:30", "5:30:15 pm": "17:30",
  };
  for (const [text, want] of Object.entries(cases)) assert.equal(parseClock(text), want, text);
});

test("empty is empty, nonsense and impossible times are null", () => {
  assert.equal(parseClock(""), "");
  assert.equal(parseClock("  "), "");
  for (const bad of ["24:00", "17:60", "13pm", "0am", "noon", "1:2", "17:30:00x", "17:30:60", "17.30:00", "１７"]) {
    assert.equal(parseClock(bad), null, bad);
  }
});

test("formatClock writes the server's two formats", () => {
  assert.equal(formatClock("17:30", "H:i"), "17:30");
  assert.equal(formatClock("17:30", "h:i A"), "05:30 PM");
  assert.equal(formatClock("00:05", "h:i A"), "12:05 AM");
  assert.equal(formatClock("12:00", "h:i A"), "12:00 PM");
  assert.equal(formatClock("", "H:i"), "");
  // Every 12-hour text reads back.
  for (let h = 0; h < 24; h++) {
    const hhmm = String(h).padStart(2, "0") + ":15";
    assert.equal(parseClock(formatClock(hhmm, "h:i A")), hhmm);
  }
});

// ── Zones ─────────────────────────────────────────────────────────────────

test("offsets: IANA per instant (DST), legacy fixed, unknown null", () => {
  const tallinn = { zone: "Europe/Tallinn" };
  assert.equal(zoneOffset(tallinn, utc("2026-01-15T12:00:00Z")), 120);
  assert.equal(zoneOffset(tallinn, utc("2026-07-15T12:00:00Z")), 180);
  assert.equal(zoneOffset({ zone: "Asia/Kolkata" }, utc("2026-07-15T12:00:00Z")), 330);
  assert.equal(zoneOffset({ offset: "-300" }, 0), -300);
  assert.equal(zoneOffset({ offset: 0 }, 0), 0);
  assert.equal(zoneOffset({ zone: "Not/AZone" }, 0), null);
});

test("wall clock to UTC, either side of a DST change", () => {
  const ny = { zone: "America/New_York" };
  assert.equal(wallToUtc("2026-01-10T09:00", ny), utc("2026-01-10T14:00:00Z"));
  assert.equal(wallToUtc("2026-07-10T09:00", ny), utc("2026-07-10T13:00:00Z"));
  assert.equal(wallToUtc("2026-12-12T19:00", { offset: 120 }), utc("2026-12-12T17:00:00Z"));
  assert.equal(wallToUtc("garbage", ny), null);
});

test("a skipped hour is the instant the clocks jump to (as TimeZone.from_wall/2)", () => {
  // Tallinn, 29 March 2026: 03:00 EET becomes 04:00 EEST at 01:00Z.
  assert.equal(wallToUtc("2026-03-29T03:30", { zone: "Europe/Tallinn" }), utc("2026-03-29T01:00:00Z"));
  // New York, 8 March 2026: 02:00 EST becomes 03:00 EDT at 07:00Z.
  assert.equal(wallToUtc("2026-03-08T02:30", { zone: "America/New_York" }), utc("2026-03-08T07:00:00Z"));
});

test("a repeated hour is its first occurrence", () => {
  // Tallinn, 25 October 2026: 03:30 happens at 00:30Z (EEST) and 01:30Z (EET).
  assert.equal(wallToUtc("2026-10-25T03:30", { zone: "Europe/Tallinn" }), utc("2026-10-25T00:30:00Z"));
});

test("the first repeated hour and spring gap work east of UTC+12", () => {
  const auckland = { zone: "Pacific/Auckland" };
  assert.equal(wallToUtc("2026-04-05T02:30", auckland), utc("2026-04-04T13:30:00Z"));
  assert.equal(wallToUtc("2026-09-27T02:30", auckland), utc("2026-09-26T14:00:00Z"));
});

test("the difference is judged at the entered instant", () => {
  // London and Lisbon agree all year; London and Tallinn never do.
  assert.equal(zoneDifference("2026-07-01T12:00", { zone: "Europe/London" }, "Europe/Lisbon", 0).differs, false);
  assert.equal(zoneDifference("2026-07-01T12:00", { zone: "Europe/London" }, "Europe/Tallinn", 0).differs, true);
  // UTC agrees with London in winter only.
  assert.equal(zoneDifference("2026-01-10T12:00", { offset: 0 }, "Europe/London", 0).differs, false);
  assert.equal(zoneDifference("2026-07-10T12:00", { offset: 0 }, "Europe/London", 0).differs, true);
  // A site on a legacy +2 and a browser in Tallinn: same in winter, not in summer.
  assert.equal(zoneDifference("2026-01-10T12:00", { offset: 120 }, "Europe/Tallinn", 0).differs, false);
  assert.equal(zoneDifference("2026-07-10T12:00", { offset: 120 }, "Europe/Tallinn", 0).differs, true);
  // No browser zone: nothing to say.
  assert.equal(zoneDifference("2026-07-10T12:00", { offset: 0 }, null, 0), null);
});

test("the DST weeks where the US has moved and Europe has not", () => {
  // 10–28 March 2026 New York is UTC−4, London still UTC+0: 4 hours apart,
  // 5 the rest of the winter. The notice says the time at that instant.
  const d = { zone: "Europe/London", locale: "en-GB", timeFormat: "H:i", noticePrefix: "Site time (Europe/London).", noticeValue: "Your time: {time} ({zone}).", noticeEmpty: "You are in {zone}." };
  assert.match(zoneNoticeText(d, "2026-03-20T12:00", "America/New_York", 0), /08:00/);
  assert.match(zoneNoticeText(d, "2026-02-20T12:00", "America/New_York", 0), /07:00/);
});

test("the notice text: value, empty, matching zones", () => {
  const d = {
    zone: "Europe/Tallinn", locale: "en-GB", timeFormat: "H:i",
    noticePrefix: "Site time (Europe/Tallinn).", noticeValue: "Your time: {time} ({zone}).", noticeEmpty: "You are in {zone}.",
  };
  const text = zoneNoticeText(d, "2026-12-12T19:00", "America/New_York", 0);
  assert.match(text, /^Site time \(Europe\/Tallinn\)\. Your time: .*12:00.* \(America\/New York\)\.$/);
  assert.match(text, /Sat/);
  assert.equal(zoneNoticeText(d, "", "America/New_York", utc("2026-12-12T12:00:00Z")),
    "Site time (Europe/Tallinn). You are in America/New York.");
  assert.equal(zoneNoticeText(d, "2026-12-12T19:00", "Europe/Tallinn", 0), "");
  assert.equal(zoneNoticeText(d, "2026-12-12T19:00", "Europe/Helsinki", 0), "", "same offset, other name");
  // The local day can differ from the site's.
  assert.match(zoneNoticeText(d, "2026-12-12T03:00", "America/Los_Angeles", 0), /Fri.*17:00/);
  // 12-hour sites read the local time on a 12-hour clock.
  assert.match(zoneNoticeText({ ...d, timeFormat: "h:i A", locale: "en-US" }, "2026-12-12T19:00", "America/New_York", 0), /12:00\s?PM/);
  // A legacy offset site.
  assert.match(zoneNoticeText({ ...d, zone: undefined, offset: "0" }, "2026-12-12T19:00", "Europe/Tallinn", 0), /21:00/);
});

test("zoneClock: now on the site's wall clock", () => {
  assert.equal(zoneClock({ zone: "Europe/Tallinn" }, utc("2026-07-01T06:18:30Z")), "09:18");
  assert.equal(zoneClock({ offset: -300 }, utc("2026-07-01T06:18:30Z")), "01:18");
});

// ── The hook, on fake elements ────────────────────────────────────────────

const hookDef = window.PhoenixKitHooks.PkDateTimeInput;

function classList() {
  const set = new Set();
  return { add: (c) => set.add(c), remove: (c) => set.delete(c), toggle: (c, on) => (on ? set.add(c) : set.delete(c)), contains: (c) => set.has(c) };
}

function attrsOf(init = {}) {
  const attrs = { ...init };
  return {
    attrs,
    setAttribute(k, v) { attrs[k] = String(v); },
    removeAttribute(k) { delete attrs[k]; },
    getAttribute(k) { return k in attrs ? attrs[k] : null; },
    hasAttribute(k) { return k in attrs; },
  };
}

function makeHook({ kind = "datetime", value = "", date = "", time = "", dataset = {}, form = { hasAttribute: () => true } } = {}) {
  const events = [];
  const valueEl = Object.assign(attrsOf(value ? { value } : {}), {
    value, defaultValue: value, form,
    dispatchEvent(e) { events.push([e.type, this.value]); },
  });
  const dateValueEl = kind === "datetime" ? { value: date, dispatchEvent(e) { events.push(["date-" + e.type, this.value]); } } : null;
  const timeEl = Object.assign(attrsOf(), {
    value: time, defaultValue: time, classList: classList(), validity: "",
    setCustomValidity(m) { this.validity = m; },
    focus() { global.document.activeElement = timeEl; },
  });
  const hint = { textContent: "" };
  const notice = { textContent: "" };
  const el = Object.assign(attrsOf(), {
    dataset: { kind, timeFormat: "H:i", defaultTime: "00:00", notice: "true", zone: "Europe/Tallinn", locale: "en-GB",
      noticePrefix: "Site time (Europe/Tallinn).", noticeValue: "Your time: {time} ({zone}).", noticeEmpty: "You are in {zone}.",
      expected: "Expected a time like 17:30", rangeMessage: "Pick a time between …", ...dataset },
    addEventListener: noop,
    contains: () => false,
    closest: () => null,
    querySelector(sel) {
      return { "[data-dt-value]": valueEl, "[data-dt-time]": timeEl, "[data-date-value]": dateValueEl,
        "[data-dt-hint]": hint, "[data-dt-notice]": notice, "[data-dt-parts]": null }[sel] || null;
    },
  });
  const hook = Object.assign(Object.create(hookDef), { el });
  hook.js = () => ({ setAttribute(node, k, v) { node.setAttribute(k, v); } });
  global.document.activeElement = null;
  hook.mounted();
  hook.zone = "America/New_York";
  return { hook, el, valueEl, dateValueEl, timeEl, hint, notice, events };
}

const stopEvent = (type, target, extra = {}) => ({ type, target, stopped: false, prevented: false,
  stopPropagation() { this.stopped = true; }, preventDefault() { this.prevented = true; }, ...extra });

test("mount enhances and marks the value element invisible to the keyboard", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "19:00" });
  assert.equal(h.el.getAttribute("data-enhanced"), "");
  assert.equal(h.valueEl.getAttribute("tabindex"), "-1");
  assert.deepEqual(h.events, []);
});

test("a typed time commits on blur: one input event with the composed value", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "19:00" });
  h.timeEl.value = "530pm";
  h.hook.handle(stopEvent("focusout", h.timeEl));
  assert.deepEqual(h.events, [["input", "2026-12-12T17:30"]]);
  assert.equal(h.timeEl.value, "17:30");
});

test("typing never reaches LiveView, but the notice follows it", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "19:00" });
  h.timeEl.value = "20:00";
  const e = stopEvent("input", h.timeEl);
  h.hook.handle(e);
  assert.ok(e.stopped);
  assert.deepEqual(h.events, []);
  assert.match(h.notice.textContent, /13:00/);
});

test("the notice: shown when zones differ, empty when they match", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "19:00" });
  h.hook.refresh();
  assert.match(h.notice.textContent, /^Site time \(Europe\/Tallinn\)\. Your time: .*12:00/);
  h.hook.zone = "Europe/Tallinn";
  h.hook.refresh();
  assert.equal(h.notice.textContent, "");
  h.hook.zone = "America/New_York";
  h.el.dataset.notice = "";
  h.hook.refresh();
  assert.equal(h.notice.textContent, "", "notice={false}");
});

test("a picked date commits at once, with the default time", () => {
  const h = makeHook({ date: "", time: "" });
  h.dateValueEl.value = "2026-12-19";
  const e = stopEvent("input", h.dateValueEl);
  h.hook.handle(e);
  assert.ok(e.stopped, "the date part's event stops at the field");
  assert.deepEqual(h.events, [["input", "2026-12-19T00:00"]]);
  assert.equal(h.timeEl.value, "00:00");
});

test("default_time=\"now\" takes the time now in the zone", () => {
  const h = makeHook({ dataset: { defaultTime: "now" } });
  h.dateValueEl.value = "2026-12-19";
  h.hook.handle(stopEvent("input", h.dateValueEl));
  assert.match(h.events[0][1], /^2026-12-19T\d{2}:\d{2}$/);
  assert.equal(h.events[0][1].slice(11), zoneClock({ zone: "Europe/Tallinn" }, Date.now()));
});

test("clearing the date empties the field, time included", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "19:00" });
  h.dateValueEl.value = "";
  h.hook.handle(stopEvent("input", h.dateValueEl));
  assert.deepEqual(h.events, [["input", ""]]);
  assert.equal(h.timeEl.value, "");
  assert.equal(h.notice.textContent, "Site time (Europe/Tallinn). You are in America/New York.");
});

test("text that is not a time is rejected: value unchanged, marked, kept over a patch", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "19:00" });
  h.timeEl.value = "late";
  const enter = stopEvent("keydown", h.timeEl, { key: "Enter", isComposing: false });
  h.hook.handle(enter);
  assert.ok(enter.prevented);
  assert.deepEqual(h.events, []);
  assert.equal(h.timeEl.validity, "Expected a time like 17:30");
  assert.equal(h.hint.textContent, "Expected a time like 17:30");
  assert.ok(h.timeEl.classList.contains("input-error"));
  h.timeEl.value = "19:00"; // the patch
  h.hook.updated();
  assert.equal(h.timeEl.value, "late");
  h.timeEl.value = "18";
  h.hook.handle(stopEvent("focusout", h.timeEl));
  assert.equal(h.timeEl.validity, "");
  assert.deepEqual(h.events, [["input", "2026-12-12T18:00"]]);
});

test("min/max are checked on the composed value", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "19:00", dataset: { max: "2026-12-12T20:00" } });
  h.timeEl.value = "21:00";
  assert.equal(h.hook.compose(), false);
  assert.equal(h.hint.textContent, "Pick a time between …");
  h.timeEl.value = "20:00";
  assert.equal(h.hook.compose(), true);
});

test("the server moving the value rewrites the time text", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "19:00" });
  h.valueEl.attrs.value = "2026-12-13T08:15";
  h.valueEl.value = "2026-12-13T08:15";
  h.hook.updated();
  assert.equal(h.timeEl.value, "08:15");
  // The date part is told quietly (its own hook rewrites the text).
  assert.deepEqual(h.events, [["date-input", "2026-12-13"]]);
});

test("the echo of our own value is not the server moving it", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "19:00" });
  h.timeEl.value = "20:00";
  h.hook.compose();
  h.valueEl.attrs.value = "2026-12-12T20:00";
  h.timeEl.value = "20:00";
  h.hook.updated();
  assert.equal(h.events.length, 1);
});

test("a stored text the input cannot hold is not taken for a pick at mount", () => {
  const h = makeHook({ value: "", date: "2026-12-12", time: "late" });
  // The browser sanitised "2026-12-12Tlate" to "", defaultValue keeps it.
  assert.deepEqual(h.events, []);
  assert.ok(h.timeEl.classList.contains("input-error"));
});

test("time_input: HH:MM is the value; the notice reads it on the anchor date", () => {
  const h = makeHook({ kind: "time", value: "09:30", time: "09:30", dataset: { date: "2026-07-01" } });
  h.timeEl.value = "10";
  h.hook.handle(stopEvent("focusout", h.timeEl));
  assert.deepEqual(h.events, [["input", "10:00"]]);
  // 10:00 in Tallinn on 1 July is 03:00 in New York.
  assert.match(h.notice.textContent, /03:00/);
  h.timeEl.value = "";
  h.hook.handle(stopEvent("focusout", h.timeEl));
  assert.deepEqual(h.events[1], ["input", ""]);
});

test("time_input: an empty field's notice is judged on the anchor date, not today", () => {
  // UTC and London agree in winter and differ by an hour on 1 July.
  const h = makeHook({ kind: "time", dataset: { date: "2026-07-01", zone: "Etc/UTC" } });
  h.hook.zone = "Europe/London";
  h.hook.notice("");
  assert.match(h.notice.textContent, /You are in Europe\/London\./);
  const winter = makeHook({ kind: "time", dataset: { date: "2026-12-01", zone: "Etc/UTC" } });
  winter.hook.zone = "Europe/London";
  winter.hook.notice("");
  assert.equal(winter.notice.textContent, "");
});

test("live_clock ticks the time placeholder (after empty_text in a time_input)", () => {
  const h = makeHook({ kind: "time", dataset: { liveClock: "true", emptyText: "Now" } });
  assert.match(h.timeEl.getAttribute("placeholder"), /^Now · \d{2}:\d{2}$/);
  h.hook.destroyed();
  const d = makeHook({ dataset: { liveClock: "true" } });
  assert.match(d.timeEl.getAttribute("placeholder"), /^\d{2}:\d{2}$/);
  d.hook.destroyed();
});

// The list of times, with a fake popover.
function withList(h) {
  let open = false;
  const options = ["08:00", "08:30", "09:00"].map((hhmm) => ({
    hhmm, offsetTop: 0, focused: false, attrs: {},
    getAttribute(k) { return k === "data-dt-option" ? hhmm : this.attrs[k]; },
    setAttribute(k, v) { this.attrs[k] = v; },
    focus() { this.focused = true; global.document.activeElement = this; },
    closest(sel) { return sel === "[data-dt-option]" ? this : null; },
  }));
  const list = {
    style: {}, offsetWidth: 100, offsetHeight: 200, clientHeight: 200, scrollTop: 0,
    matches: (sel) => sel === ":popover-open" && open,
    showPopover() { open = true; },
    hidePopover() { open = false; },
    contains: (n) => options.includes(n),
    querySelectorAll: () => options,
  };
  const btn = attrsOf();
  const q = h.el.querySelector;
  h.el.querySelector = (sel) => (sel === "[data-dt-list]" ? list : sel === "[data-dt-open]" ? btn : q(sel));
  h.timeEl.getBoundingClientRect = () => ({ top: 10, bottom: 40, left: 10 });
  global.document.documentElement.clientWidth = 1000;
  global.document.documentElement.clientHeight = 800;
  return { list, options, btn, isOpen: () => open };
}

test("a time picked from the list commits and closes it", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "08:30" });
  const l = withList(h);
  h.hook.openList();
  assert.ok(l.isOpen());
  assert.ok(l.options[1].focused, "the time shown is focused");
  assert.equal(l.btn.getAttribute("aria-expanded"), "true");
  h.hook.handle(stopEvent("click", l.options[2]));
  assert.equal(l.isOpen(), false);
  assert.deepEqual(h.events, [["input", "2026-12-12T09:00"]]);
  assert.equal(h.timeEl.value, "09:00");
});

test("Escape closes only the list: the event stops at the field", () => {
  const h = makeHook({ value: "2026-12-12T19:00", date: "2026-12-12", time: "08:30" });
  const l = withList(h);
  h.hook.openList();
  const esc = stopEvent("keydown", l.options[1], { key: "Escape" });
  h.hook.handle(esc);
  assert.ok(esc.stopped && esc.prevented);
  assert.equal(l.isOpen(), false);
  // With the list closed Escape is not the field's: a dialog may close.
  const esc2 = stopEvent("keydown", h.timeEl, { key: "Escape" });
  h.hook.handle(esc2);
  assert.equal(esc2.stopped, false);
});

test("arrows move through the list", () => {
  const h = makeHook({ time: "08:00" });
  const l = withList(h);
  h.hook.openList();
  h.hook.handle(stopEvent("keydown", l.options[0], { key: "ArrowDown" }));
  assert.equal(global.document.activeElement, l.options[1]);
  h.hook.handle(stopEvent("keydown", l.options[1], { key: "End" }));
  assert.equal(global.document.activeElement, l.options[2]);
});

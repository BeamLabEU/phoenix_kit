"use strict";

// The TimeAgo hook in priv/static/assets/phoenix_kit.js: English "5m ago"
// without a language (the text it always wrote), Intl.RelativeTimeFormat in
// the element's `data-locale` with one, kept current by its timer and
// rewritten after a LiveView patch puts the server's text back.
//
// Run: mix test.js

const test = require("node:test");
const assert = require("node:assert/strict");
const { createEnv, makeHook } = require("./support/pk_env.cjs");

const MIN = 60 * 1000;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;

function setup(attrs) {
  const env = createEnv();
  env.load("phoenix_kit.js");
  const def = env.window.PhoenixKitHooks.TimeAgo;
  const el = env.makeEl("time");
  const now = env.window.Date.now();
  for (const [k, v] of Object.entries(attrs(now))) el.setAttribute(k, v);
  const hook = makeHook(def, el);
  return { env, def, el, hook, now };
}

const iso = (ms) => new Date(ms).toISOString();

test("without data-locale: the English text it always wrote", () => {
  const { el, hook } = setup((now) => ({ "data-datetime": iso(now - 5 * MIN) }));
  hook.mounted();
  assert.equal(el.textContent, "5m ago");
  hook.destroyed();
});

test("with data-locale: written in that language", () => {
  const { el, hook } = setup((now) => ({ "data-datetime": iso(now - 5 * MIN), "data-locale": "en" }));
  hook.mounted();
  assert.equal(el.textContent, new Intl.RelativeTimeFormat("en", { numeric: "auto", style: "short" }).format(-5, "minute"));
  hook.destroyed();

  const et = setup((now) => ({ "data-datetime": iso(now - 2 * HOUR), "data-locale": "et" }));
  et.hook.mounted();
  assert.equal(et.el.textContent, new Intl.RelativeTimeFormat("et", { numeric: "auto", style: "short" }).format(-2, "hour"));
  et.hook.destroyed();
});

test("data-style=long: Intl's long form; anything else is the short one", () => {
  const long = setup((now) => ({ "data-datetime": iso(now - 5 * MIN), "data-locale": "en", "data-style": "long" }));
  long.hook.mounted();
  assert.equal(long.el.textContent, new Intl.RelativeTimeFormat("en", { numeric: "auto", style: "long" }).format(-5, "minute"));
  long.hook.destroyed();

  // Russian tells the two apart for days ("3 дн. назад" / "3 дня назад").
  const days = setup((now) => ({ "data-datetime": iso(now - 3 * DAY), "data-locale": "ru", "data-style": "long" }));
  days.hook.mounted();
  const longDays = new Intl.RelativeTimeFormat("ru", { numeric: "always", style: "long" }).format(-3, "day");
  assert.equal(days.el.textContent, longDays);
  assert.notEqual(longDays, new Intl.RelativeTimeFormat("ru", { numeric: "always", style: "short" }).format(-3, "day"));
  days.hook.destroyed();

  const other = setup((now) => ({ "data-datetime": iso(now - 5 * MIN), "data-locale": "en", "data-style": "huge" }));
  other.hook.mounted();
  assert.equal(other.el.textContent, new Intl.RelativeTimeFormat("en", { numeric: "auto", style: "short" }).format(-5, "minute"));
  other.hook.destroyed();
});

test("localizedText: units chosen from the rounded value", () => {
  const { def } = setup(() => ({}));
  const rtf = new Intl.RelativeTimeFormat("en", { numeric: "auto", style: "short" });
  const t0 = Date.UTC(2026, 11, 30, 12, 0, 0);

  assert.equal(def.localizedText(t0 - 10 * 1000, t0, "en"), rtf.format(0, "second"));
  assert.equal(def.localizedText(t0 - 3590 * 1000, t0, "en"), rtf.format(-1, "hour"));
  assert.equal(def.localizedText(t0 + 3 * HOUR, t0, "en"), rtf.format(3, "hour"));
});

test("localizedText: past and future round alike", () => {
  const { def } = setup(() => ({}));
  const rtf = new Intl.RelativeTimeFormat("en", { numeric: "auto", style: "short" });
  const t0 = Date.UTC(2026, 11, 30, 12, 0, 0);

  assert.equal(def.localizedText(t0 - 90 * 1000, t0, "en"), rtf.format(-2, "minute"));
  assert.equal(def.localizedText(t0 + 90 * 1000, t0, "en"), rtf.format(2, "minute"));
  assert.equal(def.localizedText(t0 - 3570 * 1000, t0, "en"), rtf.format(-1, "hour"));
  assert.equal(def.localizedText(t0 + 3570 * 1000, t0, "en"), rtf.format(1, "hour"));
});

test("localizedText: days are counted, never \"yesterday\"", () => {
  const { def } = setup(() => ({}));
  const always = new Intl.RelativeTimeFormat("en", { numeric: "always", style: "short" });
  const t0 = Date.UTC(2026, 11, 30, 23, 45, 0);

  // 23 h 45 min back is the same calendar day: not "yesterday".
  assert.equal(def.localizedText(Date.UTC(2026, 11, 30, 0, 0, 0), t0, "en"), always.format(-1, "day"));
  assert.equal(def.localizedText(t0 - 3 * DAY, t0, "en"), always.format(-3, "day"));
  // Six and a half days is still counted; the date starts at a full week.
  assert.equal(def.localizedText(t0 - 6.5 * DAY, t0, "en"), always.format(-7, "day"));
});

test("localizedText: a week and more is the date, with the year only when it differs", () => {
  const { def } = setup(() => ({}));
  const t0 = Date.UTC(2026, 11, 30, 12, 0, 0);
  const then = Date.UTC(2026, 9, 3, 12, 0, 0);
  const older = Date.UTC(2025, 9, 3, 12, 0, 0);

  assert.equal(
    def.localizedText(then, t0, "en"),
    new Intl.DateTimeFormat("en", { day: "numeric", month: "short" }).format(new Date(then))
  );
  assert.equal(
    def.localizedText(older, t0, "en"),
    new Intl.DateTimeFormat("en", { day: "numeric", month: "short", year: "numeric" }).format(new Date(older))
  );
});

test("localizedText: a locale the browser rejects falls back to English", () => {
  const { def, el, hook } = setup((now) => ({ "data-datetime": iso(now - 5 * MIN), "data-locale": "not a locale!" }));
  assert.equal(def.localizedText(0, 1000, "not a locale!"), null);
  hook.mounted();
  assert.equal(el.textContent, "5m ago");
  hook.destroyed();
});

test("the text moves on with the clock", () => {
  const { env, el, hook } = setup((now) => ({ "data-datetime": iso(now - 2 * MIN) }));
  hook.mounted();
  assert.equal(el.textContent, "2m ago");
  env.advance(30 * 1000);
  env.runTimers();
  assert.equal(el.textContent, "3m ago");
  hook.destroyed();
});

test("updated() without data-locale leaves the text alone, as it always did", () => {
  const { el, hook } = setup((now) => ({ "data-datetime": iso(now - 5 * MIN) }));
  hook.mounted();
  el.textContent = "server";
  hook.updated();
  assert.equal(el.textContent, "server");
  hook.destroyed();
});

test("updated(): a patch that put the server's text back is rewritten", () => {
  const { el, hook } = setup((now) => ({ "data-datetime": iso(now - 5 * MIN), "data-locale": "en" }));
  hook.mounted();
  const text = el.textContent;
  el.textContent = "5m ago (server)";
  hook.updated();
  assert.equal(el.textContent, text);
  hook.destroyed();
});

test("updated(): clearing or invalidating data-datetime stops the running timer", () => {
  const { env, el, hook } = setup((now) => ({ "data-datetime": iso(now - 2 * MIN) }));
  hook.mounted();
  assert.equal(el.textContent, "2m ago");

  el.attrs["data-datetime"] = "";
  el.textContent = "—";
  hook.updated();
  env.advance(60 * 1000);
  env.runTimers();
  assert.equal(el.textContent, "—");

  hook.destroyed();
});
